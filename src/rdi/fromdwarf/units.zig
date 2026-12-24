//! The units with their source files, line tables and ranges.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const format = @import("../format.zig");
const model = @import("../make/model.zig");
const building = @import("../make/building.zig");
const helpers = @import("../frompdb/cv2r/helpers.zig");
const context = @import("context.zig");
const inline_sites = @import("inline_sites.zig");
const spans_ = @import("spans.zig");
const src_files = @import("src_files.zig");

const AT = std.dwarf.AT;
const LANG = std.dwarf.LANG;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Span = spans_.Span;

/// `DW_LANG_C23`, assigned after DWARF 5, which `std.dwarf` lacks.
const lang_c23 = 0x3e;

/// Every unit, in the image's order, with its main line table.
pub fn build(c: *Context) Allocator.Error!void {
    const f = c.f;
    c.unit_states = try c.arena.alloc(context.UnitState, f.units.len);
    var type_units: TypeUnits = .{};
    for (c.unit_states, 0..) |*state, i| {
        const unit: u32 = @intCast(i);
        if (f.units[unit].header.unit_type == std.dwarf.UT.type) {
            state.* = try type_units.state(c, unit);
            continue;
        }
        state.* = .{ .dst = try c.units.push(c.arena, f.units.len) };
        try fill(c, state, unit);
    }
}

/// The units that hold a type each. They have no code and are no units to
/// RDI; the files their types name are one table's for many of them, read
/// once.
const TypeUnits = struct {
    dst: ?*model.Unit = null,
    files: std.AutoHashMapUnmanaged(u64, src_files.UnitFiles) = .empty,

    fn state(t: *TypeUnits, c: *Context, unit: u32) Allocator.Error!context.UnitState {
        const dst = t.dst orelse blk: {
            const fresh = try c.arena.create(model.Unit);
            fresh.* = .{};
            t.dst = fresh;
            break :blk fresh;
        };
        const v = c.f.attr(.{ .unit = unit, .die = 0 }, AT.stmt_list) orelse return .{ .dst = dst };
        const gop = try t.files.getOrPut(c.arena, v.toOffset() orelse return .{ .dst = dst });
        if (!gop.found_existing) gop.value_ptr.* = try filesOf(c, unit) orelse .{};
        return .{ .dst = dst, .files = gop.value_ptr.* };
    }
};

/// The files of a unit's line program; null where it has none that reads.
fn filesOf(c: *Context, unit: u32) Allocator.Error!?src_files.UnitFiles {
    const table = (dwarf.line.ofUnit(c.arena, c.f, unit) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    }) orelse return null;
    return try .init(c.arena, rootString(c.f, unit, AT.comp_dir), table);
}

fn rootString(f: *const dwarf.File, unit: u32, name: u64) []const u8 {
    const v = f.attr(.{ .unit = unit, .die = 0 }, name) orelse return "";
    return f.string(unit, v) orelse "";
}

fn fill(c: *Context, state: *context.UnitState, unit: u32) Allocator.Error!void {
    const f = c.f;
    const dst = state.dst;
    const root: dwarf.File.Ref = .{ .unit = unit, .die = 0 };
    const name = rootString(f, unit, AT.name);
    const comp_dir = rootString(f, unit, AT.comp_dir);
    const language = if (f.attr(root, AT.language)) |v| v.toUnsigned() orelse 0 else 0;
    dst.unit_name = helpers.skipLastSlash(name);
    dst.compiler_name = rootString(f, unit, AT.producer);
    dst.source_file = if (name.len != 0) try src_files.join(c.arena, &.{ comp_dir, name }) else "";
    dst.build_path = comp_dir;
    dst.language = languageFromDwarf(language);
    for (try c.codeOf(root)) |r| {
        try building.rng1u64ChunkListPush(c.arena, &dst.voff_ranges, 64, .{ .min = r.min, .max = r.max });
    }

    if (!c.hasAny(&.{ .line_info, .source_line_maps, .inline_line_info, .normal_source_path_name_map, .udts, .scopes })) return;
    // a unit whose line program does not read goes without
    state.files = try filesOf(c, unit) orelse return;
    state.spans = try spans_.fromRows(c.arena, state.files.table.rows, @as(*const Context, c), Context.voffFromAddress);
    state.sites = try inline_sites.gather(c, unit);
    if (c.hasAny(&.{ .line_info, .source_line_maps })) {
        const everywhere = [_]dwarf.File.Range{.{ .min = 0, .max = std.math.maxInt(u64) }};
        dst.line_table = try lineTable(c, state, &everywhere, try state.sites.covers(c.arena, null));
    }
}

/// The line table of the unit's code in `ranges`, `covers` at their
/// calls' lines; null where there are no lines.
pub fn lineTable(c: *Context, state: *context.UnitState, ranges: []const dwarf.File.Range, covers: []const spans_.Cover) Allocator.Error!?*model.LineTable {
    var folded: std.ArrayList(Span) = .empty;
    for (ranges) |r| try spans_.fold(c.arena, &folded, state.spans, r, covers);
    var table: ?*model.LineTable = null;
    var rest: []const Span = folded.items;
    while (rest.len != 0) {
        const n = spans_.sequenceLen(rest);
        const seq = rest[0..n];
        rest = rest[n..];
        const src_file = try state.files.at(c.arena, &c.src_files, seq[0].file) orelse continue;
        const voffs = try c.arena.alloc(u64, n + 1);
        const lines = try c.arena.alloc(u32, n);
        for (seq, voffs[0..n], lines) |s, *voff, *l| {
            voff.* = s.min;
            l.* = s.line;
        }
        voffs[n] = seq[n - 1].max;
        const lt = table orelse blk: {
            const fresh = try c.line_tables.push(c.arena, 256);
            table = fresh;
            break :blk fresh;
        };
        _ = building.lineTablePushSequence(c.arena, &c.line_tables, lt, src_file, voffs, lines, null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // the slices were made to size
            error.SequenceSizesDiffer => unreachable,
        };
    }
    return table;
}

/// RDI's language of a `DW_LANG` value; null for one it does not name.
pub fn languageFromDwarf(language: u64) format.Language {
    return switch (language) {
        LANG.C89, LANG.C, LANG.C99, LANG.C11, LANG.C17, lang_c23 => .c,
        LANG.C_plus_plus, LANG.C_plus_plus_03, LANG.C_plus_plus_11, LANG.C_plus_plus_14, LANG.C_plus_plus_17, LANG.C_plus_plus_20, LANG.C_plus_plus_23 => .cplusplus,
        LANG.Assembly, LANG.Mips_Assembler => .masm,
        else => .null,
    };
}
