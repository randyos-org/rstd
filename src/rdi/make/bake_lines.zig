//! The line tables stage of a bake: each table's sequences joined, sorted
//! by address, and laid out as the line info sections. Ported from
//! `rdim_bake` ("gather all unsorted, joined, line table info; & sort")
//! of the RAD Debugger's `rdi_make/rdi_make_local.c` at d33d0a49 (MIT;
//! Epic Games Tools). Tables are sorted on several threads.

const std = @import("std");
const format = @import("../format.zig");
const model = @import("model.zig");
const chunk_list = @import("chunk_list.zig");
const sorting = @import("sorting.zig");
const lanes = @import("lanes.zig");
const bake_state = @import("bake_state.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;
const SortKey = sorting.SortKey;

/// `RDIM_LineRec`, without the columns the bake does not write.
const LineRec = struct {
    file_id: u32 = 0,
    line_num: u32 = 0,
};

/// Where one table's records go, in the shared buffers and the output.
const TableLayout = struct {
    table: *const model.LineTable,
    key_off: usize,
    key_count: usize,
    rec_off: usize,
    bounds_off: usize,
};

const Ctx = struct {
    layouts: []const TableLayout,
    baked: []const format.LineTable,
    voffs: []u64,
    lines: []format.Line,
    keys: []SortKey,
    swap: []SortKey,
    recs: []LineRec,
    bounds: []u64,

    fn run(c: Ctx, i: usize) void {
        const l = c.layouts[i];
        const keys = c.keys[l.key_off..][0..l.key_count];
        const recs = c.recs[l.rec_off..];
        var k: usize = 0;
        var r: usize = 0;
        var seq_it = l.table.first_seq;
        while (seq_it) |seq_n| : (seq_it = seq_n.next) {
            const seq = &seq_n.v;
            const file_id: u32 = @truncate(chunk_list.idxOf(seq.src_file));
            for (0..@intCast(seq.line_count)) |line_idx| {
                keys[k] = .{ .key = seq.voffs[line_idx], .val = r + 1 };
                recs[r] = .{ .file_id = file_id, .line_num = seq.line_nums[line_idx] };
                k += 1;
                r += 1;
            }
            keys[k] = .{ .key = seq.voffs[@intCast(seq.line_count)], .val = 0 };
            k += 1;
        }
        const sorted = sorting.sortKeyArray(keys, c.swap[l.key_off..][0..l.key_count], c.bounds[l.bounds_off..][0 .. l.key_count + 1]);
        if (sorted.len == 0) return;
        const dst = c.baked[i + 1];
        const voffs = c.voffs[dst.voffs_base_idx..][0 .. sorted.len + 1];
        const lines = c.lines[dst.lines_base_idx..][0..sorted.len];
        for (sorted, voffs[0..sorted.len], lines) |key, *v, *line| {
            v.* = key.key;
            line.* = if (key.val != 0) .{ .file_idx = recs[@intCast(key.val - 1)].file_id, .line_num = recs[@intCast(key.val - 1)].line_num } else .{};
        }
        voffs[sorted.len] = std.math.maxInt(u64);
    }
};

/// Lines in a table, counted from its sequences.
fn tableLineCount(t: *const model.LineTable) u64 {
    var n: u64 = 0;
    var it = t.first_seq;
    while (it) |seq| : (it = seq.next) n += seq.v.line_count;
    return n;
}

fn tableSeqCount(t: *const model.LineTable) u64 {
    var n: u64 = 0;
    var it = t.first_seq;
    while (it) |seq| : (it = seq.next) n += 1;
    return n;
}

/// The line tables, their sorted addresses and lines, and the one empty
/// column the reference writes.
pub fn bakeLineTables(s: *State) Allocator.Error!void {
    const tables_count: usize = @intCast(s.params.line_tables.total_count);
    const layouts = try s.scratch.alloc(TableLayout, tables_count);
    const baked = try bake_state.allocZeroed(s.arena, format.LineTable, tables_count + 1);

    var voffs_base: u64 = 0;
    var lines_base: u64 = 0;
    var rec_base: usize = 0;
    var bounds_base: usize = 0;
    var i: usize = 0;
    var it = s.params.line_tables.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*t| {
            if (i >= tables_count) break;
            const line_count = tableLineCount(t);
            const lines_count = line_count + tableSeqCount(t);
            const dst = &baked[i + 1];
            dst.voffs_base_idx = @truncate(voffs_base);
            dst.lines_base_idx = @truncate(lines_base);
            dst.cols_base_idx = 0;
            dst.lines_count = @truncate(lines_count);
            layouts[i] = .{
                .table = t,
                .key_off = @intCast(lines_base),
                .key_count = @intCast(lines_count),
                .rec_off = rec_base,
                .bounds_off = bounds_base,
            };
            voffs_base += lines_count + @intFromBool(lines_count != 0);
            lines_base += lines_count;
            rec_base += @intCast(line_count);
            bounds_base += @intCast(lines_count + 1);
            i += 1;
        }
    }

    const ctx: Ctx = .{
        .layouts = layouts[0..i],
        .baked = baked,
        .voffs = try bake_state.allocZeroed(s.arena, u64, voffs_base),
        .lines = try bake_state.allocZeroed(s.arena, format.Line, lines_base),
        .keys = try s.scratch.alloc(SortKey, @intCast(lines_base)),
        .swap = try s.scratch.alloc(SortKey, @intCast(lines_base)),
        .recs = try s.scratch.alloc(LineRec, rec_base),
        .bounds = try s.scratch.alloc(u64, bounds_base),
    };
    lanes.forEach(s.thread_count, i, ctx, Ctx.run);

    s.put(.line_tables, baked);
    s.put(.line_info_voffs, ctx.voffs);
    s.put(.line_info_lines, ctx.lines);
    s.put(.line_info_columns, try bake_state.allocZeroed(s.arena, format.Column, 1));
}
