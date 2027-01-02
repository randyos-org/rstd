//! Several cursors by columns: a column selection, one selection a line
//! between two columns, made at once or grown from the keyboard; cursors
//! added a line above or below the others; and the cursors aligned to the
//! same column by spaces put before them.

const std = @import("std");
const rstd = @import("rstd");
const clusters = rstd.text.clusters;
const Buffer = rstd.text.Buffer;
const columns = rstd.text.columns;
const edit_mod = @import("edit.zig");
const Selection = rstd.text.Selection;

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
    const out = try gpa.alloc(Selection, @intCast(@max(a, b) - first + 1));
    for (out, @as(usize, @intCast(first))..) |*s, row| s.* = .{
        .mark = columns.offsetOn(buf, row, from.column, tab_width),
        .cursor = columns.offsetOn(buf, row, to.column, tab_width),
    };
    return .{ .selections = out, .primary = @intCast(b - first) };
}

/// Adds a copy of each selection one line above it (`down` false) or
/// below, its cursor at the selection's goal column or its own and its mark
/// at the mark's, kept to the lines' ends; a selection with an end on the
/// first or last line has none. The primary stays. False, and nothing
/// changed, when no new selection was added.
pub fn addCursors(gpa: Allocator, buf: *Buffer, down: bool, tab_width: u64) Allocator.Error!bool {
    const sels = buf.selections.items;
    const last = buf.lineCount() - 1;
    var list: std.ArrayList(Selection) = .empty;
    defer list.deinit(gpa);
    try list.appendSlice(gpa, sels);
    for (sels) |s| {
        const cr = buf.lineOf(s.cursor);
        const mr = buf.lineOf(s.mark);
        if (if (down) @max(cr, mr) == last else @min(cr, mr) == 0) continue;
        const col = s.goal orelse columns.of(buf, s.cursor, tab_width);
        const mcol = columns.of(buf, s.mark, tab_width);
        try list.append(gpa, .{
            .cursor = columns.offsetOn(buf, if (down) cr + 1 else cr - 1, col, tab_width),
            .mark = if (s.isEmpty()) columns.offsetOn(buf, if (down) cr + 1 else cr - 1, col, tab_width) else columns.offsetOn(buf, if (down) mr + 1 else mr - 1, mcol, tab_width),
            .goal = col,
        });
    }
    const before = sels.len;
    if (list.items.len == before) return false;
    try buf.setSelections(list.items, buf.primary);
    return buf.selections.items.len != before;
}

/// Which way a column selection grows or shrinks.
pub const ColumnMove = enum { up, down, left, right };

/// A column selection made and grown from the keyboard: the corner it
/// started at, the corner moved, and enough of the selections it made to
/// tell whether they are still the buffer's.
pub const ColumnMode = struct {
    from: Point,
    to: Point,
    count: usize = 0,
    first: Selection = .{},
    last: Selection = .{},

    /// A column selection from the primary selection's mark to its cursor.
    pub fn start(buf: *const Buffer, tab_width: u64) ColumnMode {
        const p = buf.primarySelection();
        return .{
            .from = .{ .row = buf.lineOf(p.mark), .column = columns.of(buf, p.mark, tab_width) },
            .to = .{ .row = buf.lineOf(p.cursor), .column = p.goal orelse columns.of(buf, p.cursor, tab_width) },
        };
    }

    /// Whether `buf`'s selections are the last ones this made.
    pub fn holds(self: *const ColumnMode, buf: *const Buffer) bool {
        const sels = buf.selections.items;
        return self.count != 0 and sels.len == self.count and
            std.meta.eql(sels[0], self.first) and std.meta.eql(sels[sels.len - 1], self.last);
    }

    /// Moves the corner by `move`, a row up or down within the text or a
    /// column (past a whole character of several code points) left or right, not past the end of the longest line between
    /// the corners' rows, and makes the column selection the buffer's.
    pub fn step(self: *ColumnMode, gpa: Allocator, buf: *Buffer, move: ColumnMove, tab_width: u64) Allocator.Error!void {
        const last = buf.lineCount() - 1;
        switch (move) {
            .up => self.to.row -|= 1,
            .down => self.to.row = @min(self.to.row + 1, last),
            .left => self.to.column = beside(buf, self.to, false, tab_width),
            .right => {
                var widest: u64 = 0;
                var row = @min(self.from.row, self.to.row);
                while (row <= @min(@max(self.from.row, self.to.row), last)) : (row += 1) {
                    widest = @max(widest, columns.of(buf, buf.lineRange(row).max, tab_width));
                }
                if (self.to.column < widest) self.to.column = beside(buf, self.to, true, tab_width);
            },
        }
        const c = try column(gpa, buf, self.from, self.to, tab_width);
        defer gpa.free(c.selections);
        try buf.setSelections(c.selections, c.primary);
        const sels = buf.selections.items;
        self.count = sels.len;
        self.first = sels[0];
        self.last = sels[sels.len - 1];
    }
};

/// The column one right or left of `at`'s, or at the other side of a
/// character of several code points that ends or begins at it on its row.
fn beside(buf: *const Buffer, at: Point, right: bool, tab_width: u64) u64 {
    const line = buf.lineRange(@min(at.row, buf.lineCount() - 1));
    const from = columns.offsetIn(buf, line, at.column, tab_width);
    const to = if (right) clusters.next(buf, from) else clusters.prev(buf, from);
    const lo = @min(from, to);
    const hi = @max(from, to);
    if (lo >= line.min and hi <= line.max and buf.nextChar(lo) < hi and columns.of(buf, from, tab_width) == at.column)
        return columns.of(buf, to, tab_width);
    return if (right) at.column + 1 else at.column -| 1;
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
