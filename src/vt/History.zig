//! The lines that scrolled off the top of a terminal's screen, oldest
//! first, up to a number of lines; the oldest go first once it is full.
const std = @import("std");
const Cell = @import("cell.zig").Cell;

const History = @This();

cells: []Cell = &.{},
/// Per line: it wrapped at the screen's edge into the next.
wraps: []bool = &.{},
columns: u16 = 0,
limit: usize = 0,
/// The ring's index of the oldest line.
start: usize = 0,
count: usize = 0,
/// The lines kept since it was made, those dropped or cleared since included,
/// so that a view scrolled up can stay on its lines as more come.
total: u64 = 0,

/// A history of up to `limit` lines of `columns` cells.
pub fn init(gpa: std.mem.Allocator, columns: u16, limit: usize) std.mem.Allocator.Error!History {
    const cells = try gpa.alloc(Cell, @as(usize, columns) * limit);
    errdefer gpa.free(cells);
    const wraps = try gpa.alloc(bool, limit);
    return .{ .cells = cells, .wraps = wraps, .columns = columns, .limit = limit };
}

pub fn deinit(self: *History, gpa: std.mem.Allocator) void {
    gpa.free(self.cells);
    gpa.free(self.wraps);
    self.* = .{};
}

/// Line `i`, 0 the oldest.
pub fn line(self: *const History, i: usize) []const Cell {
    return self.slot(i);
}

/// Whether line `i` wrapped into the next.
pub fn wrapped(self: *const History, i: usize) bool {
    return self.wraps[self.index(i)];
}

/// Keeps `row`, cut or padded to the history's width; `wrap` if it wrapped
/// into the line after it.
pub fn push(self: *History, row: []const Cell, wrap: bool) void {
    if (self.limit == 0) return;
    self.total +%= 1;
    if (self.count < self.limit) {
        self.count += 1;
    } else {
        self.start = (self.start + 1) % self.limit;
    }
    copyLine(self.slot(self.count - 1), row);
    self.wraps[self.index(self.count - 1)] = wrap;
}

pub fn clear(self: *History) void {
    self.start = 0;
    self.count = 0;
}

/// Gives every line `columns` cells, cutting or padding them.
pub fn resize(self: *History, gpa: std.mem.Allocator, columns: u16) std.mem.Allocator.Error!void {
    if (columns == self.columns) return;
    var next = try init(gpa, columns, self.limit);
    for (0..self.count) |i| next.push(self.line(i), self.wrapped(i));
    next.total = self.total;
    self.deinit(gpa);
    self.* = next;
}

fn index(self: *const History, i: usize) usize {
    return (self.start + i) % self.limit;
}

fn slot(self: *const History, i: usize) []Cell {
    return self.cells[self.index(i) * self.columns ..][0..self.columns];
}

/// Copies `from` into `to`, cut (a wide character cut in half is blanked)
/// or padded with blank cells.
pub fn copyLine(to: []Cell, from: []const Cell) void {
    const n = @min(to.len, from.len);
    @memcpy(to[0..n], from[0..n]);
    @memset(to[n..], .{});
    if (n > 0 and to[n - 1].part == .left and n < from.len) to[n - 1] = .{ .style = to[n - 1].style };
}
