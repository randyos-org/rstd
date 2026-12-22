//! Text selected on a terminal's screen: from the cell where it was begun
//! to the cell it reaches, in reading order, across the history and the
//! screen (`Screen.line`).
const std = @import("std");
const Screen = @import("Screen.zig");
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

/// The columns of line `i` selected, as a start and an end past the last;
/// null if none.
pub fn columnsOf(self: Selection, i: usize, width: usize) ?[2]usize {
    const p = self.ordered();
    if (i < p[0].line or i > p[1].line) return null;
    const from: usize = if (i == p[0].line) p[0].column else 0;
    const to: usize = if (i == p[1].line) @as(usize, p[1].column) + 1 else width;
    if (from >= @min(to, width)) return null;
    return .{ from, @min(to, width) };
}

/// The selected text of `screen` as UTF-8, a line feed ending each line
/// but the last, with the blanks at the ends of the lines left out.
pub fn text(self: Selection, gpa: std.mem.Allocator, screen: *const Screen) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const p = self.ordered();
    const last = @min(p[1].line, screen.lineCount() -| 1);
    var i = p[0].line;
    while (i <= last) : (i += 1) {
        const cells = screen.line(i);
        if (self.columnsOf(i, cells.len)) |c| try appendCells(gpa, &out, trimEnd(cells[c[0]..c[1]]));
        if (i < last) try out.append(gpa, '\n');
    }
    return out.toOwnedSlice(gpa);
}

fn trimEnd(cells: []const Cell) []const Cell {
    var end = cells.len;
    while (end > 0 and cells[end - 1].char == ' ') end -= 1;
    return cells[0..end];
}

fn appendCells(gpa: std.mem.Allocator, out: *std.ArrayList(u8), cells: []const Cell) std.mem.Allocator.Error!void {
    for (cells) |c| {
        var buf: [4]u8 = undefined;
        // a control character drawn as a blank copies as one
        const char: u21 = if (c.char < 0x20) ' ' else c.char;
        const n = std.unicode.utf8Encode(char, &buf) catch blk: {
            buf[0] = '?';
            break :blk 1;
        };
        try out.appendSlice(gpa, buf[0..n]);
    }
}
