//! The lines that scrolled off the top of a terminal's screen, oldest
//! first, up to a number of lines; the oldest go first once it is full.
const std = @import("std");
const Cell = @import("cell.zig").Cell;

const History = @This();

cells: []Cell = &.{},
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
    return .{ .cells = cells, .columns = columns, .limit = limit };
}

pub fn deinit(self: *History, gpa: std.mem.Allocator) void {
    gpa.free(self.cells);
    self.* = .{};
}

/// Line `i`, 0 the oldest.
pub fn line(self: *const History, i: usize) []const Cell {
    return self.slot(i);
}

/// Keeps `row`, cut or padded to the history's width.
pub fn push(self: *History, row: []const Cell) void {
    if (self.limit == 0) return;
    self.total +%= 1;
    const dest = if (self.count < self.limit) blk: {
        self.count += 1;
        break :blk self.slot(self.count - 1);
    } else blk: {
        const s = self.slot(0);
        self.start = (self.start + 1) % self.limit;
        break :blk s;
    };
    copyLine(dest, row);
}

pub fn clear(self: *History) void {
    self.start = 0;
    self.count = 0;
}

/// Gives every line `columns` cells, cutting or padding them.
pub fn resize(self: *History, gpa: std.mem.Allocator, columns: u16) std.mem.Allocator.Error!void {
    if (columns == self.columns) return;
    var next = try init(gpa, columns, self.limit);
    for (0..self.count) |i| next.push(self.line(i));
    next.total = self.total;
    self.deinit(gpa);
    self.* = next;
}

fn slot(self: *const History, i: usize) []Cell {
    const at = (self.start + i) % self.limit * self.columns;
    return self.cells[at..][0..self.columns];
}

/// Copies `from` into `to`, cut or padded with blank cells.
pub fn copyLine(to: []Cell, from: []const Cell) void {
    const n = @min(to.len, from.len);
    @memcpy(to[0..n], from[0..n]);
    @memset(to[n..], .{});
}
