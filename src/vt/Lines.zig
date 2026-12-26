//! The cells of the lines a view read from a terminal, by their index in
//! the history and the screen, kept across changes: a change reads again
//! only the screen's rows libghostty-vt says changed (its render state's
//! dirty rows), and lines dropped from the history's top move the rest up.

const std = @import("std");
const Cell = @import("cell.zig").Cell;

const Lines = @This();
const Allocator = std.mem.Allocator;

/// Null where a line has not been read since it changed.
items: std.ArrayList(?[]Cell) = .empty,

pub fn deinit(self: *Lines, gpa: Allocator) void {
    self.clear(gpa);
    self.items.deinit(gpa);
}

/// Forgets every line.
pub fn clear(self: *Lines, gpa: Allocator) void {
    for (self.items.items) |l| if (l) |cells| gpa.free(cells);
    self.items.clearRetainingCapacity();
}

/// Forgets line `i`.
pub fn drop(self: *Lines, gpa: Allocator, i: usize) void {
    if (i >= self.items.items.len) return;
    if (self.items.items[i]) |cells| gpa.free(cells);
    self.items.items[i] = null;
}

/// Forgets the first `n` lines, the rest moving up by as many.
pub fn shift(self: *Lines, gpa: Allocator, n: usize) void {
    const k = @min(n, self.items.items.len);
    for (self.items.items[0..k]) |l| if (l) |cells| gpa.free(cells);
    self.items.replaceRangeAssumeCapacity(0, k, &.{});
}

/// Line `i`, or null if it was not read since it changed.
pub fn get(self: *const Lines, i: usize) ?[]Cell {
    if (i >= self.items.items.len) return null;
    return self.items.items[i];
}

/// Keeps `cells`, line `i`'s, which this then owns.
pub fn put(self: *Lines, gpa: Allocator, i: usize, cells: []Cell) Allocator.Error!void {
    while (self.items.items.len <= i) try self.items.append(gpa, null);
    self.drop(gpa, i);
    self.items.items[i] = cells;
}
