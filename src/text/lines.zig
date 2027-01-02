//! Editing the lines the selections touch: line comments put in or taken
//! out, lines moved up or down past their neighbor, copied below
//! themselves or sorted, and the selected text's letters made upper or
//! lower case. Each is one step of the buffer's history. A line's ending
//! stays where it is when lines change places, so that the last line
//! keeps having none.

const std = @import("std");
const rstd = @import("rstd");
const Buffer = rstd.text.Buffer;
const edit_mod = @import("edit.zig");
const Range = rstd.text.Range;
const Selection = rstd.text.Selection;

const Allocator = std.mem.Allocator;
const EditError = edit_mod.EditError;
const Replacement = edit_mod.Replacement;

/// Lines `first` to `last`, both included.
pub const Block = struct { first: u64, last: u64 };

/// The lines the selections touch, in order, neighbors joined, in `gpa`.
/// A selection that ends at a line's start does not touch that line.
pub fn touched(gpa: Allocator, buf: *const Buffer) Allocator.Error![]Block {
    var out: std.ArrayList(Block) = .empty;
    errdefer out.deinit(gpa);
    for (buf.selections.items) |s| {
        const r = s.range();
        const first = buf.lineOf(r.min);
        var last = buf.lineOf(r.max);
        if (r.max > r.min and last > first and buf.lineStart(last) == r.max) last -= 1;
        if (out.items.len != 0) {
            const prev = &out.items[out.items.len - 1];
            if (first <= prev.last + 1) {
                prev.last = @max(prev.last, last);
                continue;
            }
        }
        try out.append(gpa, .{ .first = first, .last = last });
    }
    return out.toOwnedSlice(gpa);
}

/// The bytes after line `row`'s text up to the next line: its ending.
fn endingRange(buf: *const Buffer, row: u64) Range {
    return .{ .min = buf.lineRange(row).max, .max = buf.lineStart(row + 1) };
}

/// Where line `row`'s text first has a byte other than a space or tab.
fn indentEnd(buf: *const Buffer, row: u64) u64 {
    const line = buf.lineRange(row);
    var o = line.min;
    while (o < line.max and (buf.byteAt(o) == ' ' or buf.byteAt(o) == '\t')) o += 1;
    return o;
}

fn isBlank(buf: *const Buffer, row: u64) bool {
    return indentEnd(buf, row) == buf.lineRange(row).max;
}

/// Whether line `row`'s text after its indentation starts with `prefix`.
fn startsWith(buf: *const Buffer, row: u64, prefix: []const u8) bool {
    const at = indentEnd(buf, row);
    if (buf.lineRange(row).max - at < prefix.len) return false;
    for (prefix, 0..) |c, i| if (buf.byteAt(at + i) != c) return false;
    return true;
}

/// Takes `prefix` (and one space after it) out of the lines the selections
/// touch when every one of them that is not blank has it, else puts
/// `prefix` and a space in each, at the least indentation of its block.
/// False when there is no line that is not blank.
pub fn toggleComment(gpa: Allocator, buf: *Buffer, prefix: []const u8) EditError!bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const blocks = try touched(arena, buf);
    var all = true;
    var any = false;
    for (blocks) |b| for (@intCast(b.first)..@intCast(b.last + 1)) |row| {
        if (isBlank(buf, row)) continue;
        any = true;
        all = all and startsWith(buf, row, prefix);
    };
    if (!any or prefix.len == 0) return false;
    var reps: std.ArrayList(Replacement) = .empty;
    for (blocks) |b| {
        if (all) {
            for (@intCast(b.first)..@intCast(b.last + 1)) |row| {
                if (isBlank(buf, row)) continue;
                const at = indentEnd(buf, row);
                var end = at + prefix.len;
                if (end < buf.lineRange(row).max and buf.byteAt(end) == ' ') end += 1;
                try reps.append(arena, .{ .range = .{ .min = at, .max = end }, .text = "" });
            }
            continue;
        }
        var least: u64 = std.math.maxInt(u64);
        for (@intCast(b.first)..@intCast(b.last + 1)) |row| {
            if (!isBlank(buf, row)) least = @min(least, indentEnd(buf, row) - buf.lineStart(row));
        }
        const text = try std.mem.concat(arena, u8, &.{ prefix, " " });
        for (@intCast(b.first)..@intCast(b.last + 1)) |row| {
            if (isBlank(buf, row)) continue;
            const at = buf.lineStart(row) + least;
            try reps.append(arena, .{ .range = .{ .min = at, .max = at }, .text = text });
        }
    }
    buf.closeStep();
    try buf.edit(reps.items, null, buf.primary, .other);
    return true;
}

/// The lines of a block and their endings, read from the buffer.
const Lines = struct {
    texts: [][]const u8,
    endings: [][]const u8,

    fn read(arena: Allocator, buf: *const Buffer, first: u64, last: u64) Allocator.Error!Lines {
        const n: usize = @intCast(last - first + 1);
        const out: Lines = .{ .texts = try arena.alloc([]const u8, n), .endings = try arena.alloc([]const u8, n) };
        for (out.texts, out.endings, 0..) |*t, *e, i| {
            const row = first + i;
            t.* = try buf.slice(arena, buf.lineRange(row));
            e.* = try buf.slice(arena, endingRange(buf, row));
        }
        return out;
    }

    /// The text of the lines in the order `order` gives, each ending kept
    /// at its place; and where each of those lines starts, in `starts`.
    fn join(self: Lines, arena: Allocator, order: []const usize, starts: []u64) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (order, starts, self.endings) |k, *s, e| {
            s.* = out.items.len;
            try out.appendSlice(arena, self.texts[k]);
            try out.appendSlice(arena, e);
        }
        return out.items;
    }
};

/// Moves the lines the selections touch one line up, or down, past the
/// line beside each block, the selections with them. False, and nothing
/// moved, when a block is at that end of the text.
pub fn move(gpa: Allocator, buf: *Buffer, down: bool) EditError!bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const blocks = try touched(arena, buf);
    const last_line = buf.lineCount() - 1;
    for (blocks) |b| if (if (down) b.last == last_line else b.first == 0) return false;
    var reps: std.ArrayList(Replacement) = .empty;
    const after = try arena.dupe(Selection, buf.selections.items);
    for (blocks) |b| {
        // the block and the line it passes
        const first = if (down) b.first else b.first - 1;
        const last = if (down) b.last + 1 else b.last;
        const lines: Lines = try .read(arena, buf, first, last);
        const n = lines.texts.len;
        const order = try arena.alloc(usize, n);
        // the old line each new line is; and the new place of each old line
        const place = try arena.alloc(usize, n);
        for (order, 0..) |*o, i| o.* = if (down) (if (i == 0) n - 1 else i - 1) else (if (i == n - 1) 0 else i + 1);
        for (order, 0..) |o, i| place[o] = i;
        const starts = try arena.alloc(u64, n);
        const start = buf.lineStart(first);
        const text = try lines.join(arena, order, starts);
        try reps.append(arena, .{ .range = .{ .min = start, .max = buf.lineStart(last + 1) }, .text = text });
        // the selections keep their columns on their lines' new rows; one
        // that ends at a line's start ends after the line before it
        for (after) |*s| {
            const max_is_cursor = s.cursor > s.mark;
            inline for (.{ &s.cursor, &s.mark }, .{ true, false }) |off, is_cursor| {
                var row = buf.lineOf(off.*);
                const ends_before = s.cursor != s.mark and is_cursor == max_is_cursor and row > 0 and buf.lineStart(row) == off.*;
                if (ends_before) row -= 1;
                if (row >= first and row <= last) {
                    const k: usize = @intCast(row - first);
                    const p = place[k];
                    off.* = start + starts[p] + if (ends_before) lines.texts[k].len + lines.endings[p].len else off.* - buf.lineStart(row);
                }
            }
        }
    }
    buf.closeStep();
    try buf.edit(reps.items, after, buf.primary, .other);
    return true;
}

/// Copies the lines the selections touch below themselves; the selections
/// go to the copies.
pub fn duplicate(gpa: Allocator, buf: *Buffer) EditError!void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const blocks = try touched(arena, buf);
    var reps: std.ArrayList(Replacement) = .empty;
    for (blocks) |b| {
        const start = buf.lineStart(b.first);
        const end = buf.lineStart(b.last + 1);
        const copy = try buf.slice(arena, .{ .min = start, .max = end });
        // the last line, without an ending, takes one before its copy
        const ends = endingRange(buf, b.last).len() != 0;
        const text = if (ends) copy else try std.mem.concat(arena, u8, &.{ buf.format.line_ending.bytes(), copy });
        try reps.append(arena, .{ .range = .{ .min = end, .max = end }, .text = text });
    }
    // a selection moves by the copies of its block and of those before it
    const after = try arena.dupe(Selection, buf.selections.items);
    for (after) |*s| inline for (.{ &s.cursor, &s.mark }) |off| {
        const row = buf.lineOf(off.*);
        var shift: u64 = 0;
        for (blocks, reps.items) |b, r| {
            if (b.first <= row) shift += r.text.len;
        }
        off.* += shift;
    };
    buf.closeStep();
    try buf.edit(reps.items, after, buf.primary, .other);
}

/// Sorts the lines of each block the selections touch by their bytes, or
/// every line of the text when no block has two lines. False when they
/// are in order already.
pub fn sort(gpa: Allocator, buf: *Buffer) EditError!bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var blocks = try touched(arena, buf);
    var several = false;
    for (blocks) |b| several = several or b.last > b.first;
    if (!several) blocks = try arena.dupe(Block, &.{.{ .first = 0, .last = buf.lineCount() - 1 }});
    var reps: std.ArrayList(Replacement) = .empty;
    for (blocks) |b| {
        if (b.last == b.first) continue;
        const lines: Lines = try .read(arena, buf, b.first, b.last);
        const order = try arena.alloc(usize, lines.texts.len);
        for (order, 0..) |*o, i| o.* = i;
        std.mem.sort(usize, order, lines.texts, struct {
            fn lt(texts: [][]const u8, a: usize, c: usize) bool {
                return std.mem.order(u8, texts[a], texts[c]) == .lt;
            }
        }.lt);
        var moved = false;
        for (order, 0..) |o, i| moved = moved or o != i;
        if (!moved) continue;
        const starts = try arena.alloc(u64, order.len);
        const text = try lines.join(arena, order, starts);
        try reps.append(arena, .{ .range = .{ .min = buf.lineStart(b.first), .max = buf.lineStart(b.last + 1) }, .text = text });
    }
    if (reps.items.len == 0) return false;
    buf.closeStep();
    try buf.edit(reps.items, buf.selections.items, buf.primary, .other);
    return true;
}

pub const Case = enum { upper, lower };

/// Makes the ASCII letters of each selection, or of the word at each
/// cursor, `case`. False when none changes.
pub fn changeCase(gpa: Allocator, buf: *Buffer, case: Case) EditError!bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var reps: std.ArrayList(Replacement) = .empty;
    var prev_end: u64 = 0;
    for (buf.selections.items) |s| {
        const r = if (s.isEmpty()) wordAt(buf, s.cursor) else s.range();
        if (r.len() == 0 or r.min < prev_end) continue;
        prev_end = r.max;
        const old = try buf.slice(arena, r);
        const new = try arena.alloc(u8, old.len);
        _ = switch (case) {
            .upper => std.ascii.upperString(new, old),
            .lower => std.ascii.lowerString(new, old),
        };
        if (!std.mem.eql(u8, old, new)) try reps.append(arena, .{ .range = r, .text = new });
    }
    if (reps.items.len == 0) return false;
    buf.closeStep();
    try buf.edit(reps.items, buf.selections.items, buf.primary, .other);
    return true;
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

/// The word around `at`, or before it; empty for none.
pub fn wordAt(buf: *const Buffer, at: u64) Range {
    const line = buf.lineRange(buf.lineOf(at));
    var lo = at;
    while (lo > line.min and isWordByte(buf.byteAt(lo - 1))) lo -= 1;
    var hi = at;
    while (hi < line.max and isWordByte(buf.byteAt(hi))) hi += 1;
    return .{ .min = lo, .max = hi };
}
