//! Text selected on a terminal's screen: from the cell where it was begun
//! to the cell it reaches, in reading order, across the history and the
//! screen (`Screen.line`).
const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Cell = @import("cell.zig").Cell;

const Selection = @This();

/// A cell: its line of the history and the screen, the oldest 0, and its column.
pub const Point = struct {
    line: usize,
    column: u16,

    pub fn before(a: Point, b: Point) bool {
        return a.line < b.line or (a.line == b.line and a.column < b.column);
    }
};

/// What a press selects, and a drag from it then grows by.
pub const Unit = enum { cell, word, line };

/// Where the selection was begun.
anchor: Point,
/// Where it reaches now.
head: Point,

/// The first and the last cell selected.
pub fn ordered(self: Selection) [2]Point {
    return if (self.head.before(self.anchor)) .{ self.head, self.anchor } else .{ self.anchor, self.head };
}

/// Whether the selection is a single cell, as a click leaves it.
pub fn empty(self: Selection) bool {
    return self.anchor.line == self.head.line and self.anchor.column == self.head.column;
}

/// The columns of line `i`, of `cells`, selected, as a start and an end past
/// the last, each wide character whole; null if none.
pub fn columnsOf(self: Selection, i: usize, cells: []const Cell) ?[2]usize {
    const p = self.ordered();
    if (i < p[0].line or i > p[1].line) return null;
    var from: usize = if (i == p[0].line) p[0].column else 0;
    var to: usize = @min(cells.len, if (i == p[1].line) @as(usize, p[1].column) + 1 else cells.len);
    if (from >= to) return null;
    if (cells[from].part == .right and from > 0) from -= 1;
    if (cells[to - 1].part == .left and to < cells.len) to += 1;
    return .{ from, to };
}

/// The selected text of `screen` as UTF-8, with the blanks at the ends of
/// the lines left out and a line feed ending each line but the last; a
/// line that wrapped at the screen's edge runs on into the next as one.
pub fn text(self: Selection, gpa: std.mem.Allocator, screen: *const Screen) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const p = self.ordered();
    const last = @min(p[1].line, screen.lineCount() -| 1);
    var i = p[0].line;
    while (i <= last) : (i += 1) {
        const cells = screen.line(i);
        const runs_on = i < last and screen.wrapped(i);
        if (self.columnsOf(i, cells)) |c| try appendCells(gpa, &out, if (runs_on) cells[c[0]..c[1]] else trimEnd(cells[c[0]..c[1]]));
        if (i < last and !runs_on) try out.append(gpa, '\n');
    }
    return out.toOwnedSlice(gpa);
}

/// The first and the last cell of the `unit` at `p` (the nearest cell if
/// `p` is past the text): a word is a run of letters, digits and `_` (or
/// of blanks, or of other characters), and a line runs on through the
/// lines it wrapped into, as both words do.
pub fn span(screen: *const Screen, p: Point, unit: Unit) [2]Point {
    const at = clamp(screen, p);
    switch (unit) {
        .cell => return .{ at, at },
        .line => {
            var first = at.line;
            while (first > 0 and screen.wrapped(first - 1)) first -= 1;
            var last = at.line;
            while (last + 1 < screen.lineCount() and screen.wrapped(last)) last += 1;
            return .{ .{ .line = first, .column = 0 }, lastOf(screen, last) };
        },
        .word => {
            const kind = classOf(cellAt(screen, at).char);
            var lo = at;
            while (prev(screen, lo)) |q| {
                if (classOf(cellAt(screen, q).char) != kind) break;
                lo = q;
            }
            var hi = at;
            while (next(screen, hi)) |q| {
                if (classOf(cellAt(screen, q).char) != kind) break;
                hi = q;
            }
            return .{ lo, hi };
        },
    }
}

/// From the span a selection was begun on to the span it reaches
/// (`span`), whichever comes first: both are selected, and all between.
pub fn between(from: [2]Point, to: [2]Point) Selection {
    if (to[0].before(from[0])) return .{ .anchor = from[1], .head = to[0] };
    return .{ .anchor = from[0], .head = if (to[1].before(from[1])) from[1] else to[1] };
}

fn clamp(screen: *const Screen, p: Point) Point {
    const l = @min(p.line, screen.lineCount() -| 1);
    const width = screen.line(l).len;
    return .{ .line = l, .column = @intCast(@min(p.column, width -| 1)) };
}

fn lastOf(screen: *const Screen, l: usize) Point {
    return .{ .line = l, .column = @intCast(screen.line(l).len -| 1) };
}

/// The cell at `p`; for the right half of a wide character, its left.
fn cellAt(screen: *const Screen, p: Point) Cell {
    const cells = screen.line(p.line);
    if (p.column >= cells.len) return .{};
    if (cells[p.column].part == .right and p.column > 0) return cells[p.column - 1];
    return cells[p.column];
}

/// The cell before `p`, on the line before if that one wrapped into it.
fn prev(screen: *const Screen, p: Point) ?Point {
    if (p.column > 0) return .{ .line = p.line, .column = p.column - 1 };
    if (p.line == 0 or !screen.wrapped(p.line - 1)) return null;
    return lastOf(screen, p.line - 1);
}

/// The cell after `p`, on the next line if this one wrapped into it.
fn next(screen: *const Screen, p: Point) ?Point {
    if (@as(usize, p.column) + 1 < screen.line(p.line).len) return .{ .line = p.line, .column = p.column + 1 };
    if (p.line + 1 >= screen.lineCount() or !screen.wrapped(p.line)) return null;
    return .{ .line = p.line + 1, .column = 0 };
}

/// Blanks, word characters, and the rest.
fn classOf(c: u21) u2 {
    if (c <= ' ') return 0;
    if (c >= 0x80 or c == '_' or std.ascii.isAlphanumeric(@intCast(c))) return 1;
    return 2;
}

fn trimEnd(cells: []const Cell) []const Cell {
    var end = cells.len;
    while (end > 0 and cells[end - 1].char == ' ' and cells[end - 1].joined().len == 0) end -= 1;
    return cells[0..end];
}

fn appendCells(gpa: std.mem.Allocator, out: *std.ArrayList(u8), cells: []const Cell) std.mem.Allocator.Error!void {
    for (cells) |*c| {
        // the right half of a wide character, and a line's padding, hold nothing
        if (c.part == .right or c.part == .pad) continue;
        // a control character drawn as a blank copies as one
        try appendChar(gpa, out, if (c.char < 0x20) ' ' else c.char);
        for (c.joined()) |m| try appendChar(gpa, out, m);
    }
}

fn appendChar(gpa: std.mem.Allocator, out: *std.ArrayList(u8), char: u21) std.mem.Allocator.Error!void {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(char, &buf) catch blk: {
        buf[0] = '?';
        break :blk 1;
    };
    try out.appendSlice(gpa, buf[0..n]);
}
