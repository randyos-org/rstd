//! Several cursors by columns: a column selection, one selection a line
//! between two columns, and the cursors aligned to the same column by
//! spaces put before them.

const std = @import("std");
const Buffer = @import("Buffer.zig");
const columns = @import("columns.zig");
const edit_mod = @import("edit.zig");
const Selection = @import("Selection.zig");

const Allocator = std.mem.Allocator;
const EditError = edit_mod.EditError;
const Point = Buffer.Point;
const Replacement = edit_mod.Replacement;

/// A column selection: its selections in order, and which is the primary.
pub const Column = struct { selections: []Selection, primary: usize };

/// The column selection from `from` to `to`, in `gpa`: on each line
/// between their rows, both included, a selection from `from`'s column
/// (its mark) to `to`'s (its cursor), each at the line's end where the
/// line is shorter. The primary one is on `to`'s row.
pub fn column(gpa: Allocator, buf: *const Buffer, from: Point, to: Point, tab_width: u64) Allocator.Error!Column {
    const last = buf.lineCount() - 1;
    const a = @min(from.row, last);
    const b = @min(to.row, last);
    const first = @min(a, b);
    const out = try gpa.alloc(Selection, @max(a, b) - first + 1);
    for (out, first..) |*s, row| s.* = .{
        .mark = columns.offsetOn(buf, row, from.column, tab_width),
        .cursor = columns.offsetOn(buf, row, to.column, tab_width),
    };
    return .{ .selections = out, .primary = @intCast(b - first) };
}

/// Puts spaces before the first selection of each line so that they all
/// begin at the same column, the furthest one's, as one step of the
/// history. False, and nothing changed, when there is one selection or
/// they begin at one column already.
pub fn alignCursors(gpa: Allocator, buf: *Buffer, tab_width: u64) EditError!bool {
    const sels = buf.selections.items;
    if (sels.len < 2) return false;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // the first selection of each line, as the selections are in order
    var starts: std.ArrayList(u64) = .empty;
    var prev_row: ?u64 = null;
    for (sels) |s| {
        const at = s.range().min;
        const row = buf.lineOf(at);
        if (prev_row == row) continue;
        prev_row = row;
        try starts.append(arena, at);
    }
    var widest: u64 = 0;
    const cols = try arena.alloc(u64, starts.items.len);
    for (cols, starts.items) |*c, at| {
        c.* = columns.of(buf, at, tab_width);
        widest = @max(widest, c.*);
    }
    var reps: std.ArrayList(Replacement) = .empty;
    for (cols, starts.items) |c, at| {
        if (c == widest) continue;
        const spaces = try arena.alloc(u8, @intCast(widest - c));
        @memset(spaces, ' ');
        try reps.append(arena, .{ .range = .{ .min = at, .max = at }, .text = spaces });
    }
    if (reps.items.len == 0) return false;
    buf.closeStep();
    try buf.edit(reps.items, null, buf.primary, .other);
    return true;
}
