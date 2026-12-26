//! A rectangle of cells, whose right and bottom are after its last, unlike
//! the console functions' own.
const console = @import("win32").system.console;
const std = @import("std");

const Rect = @This();

left: i32 = 0,
top: i32 = 0,
right: i32 = 0,
bottom: i32 = 0,

pub fn of(r: console.SMALL_RECT) Rect {
    return .{ .left = r.Left, .top = r.Top, .right = @as(i32, r.Right) + 1, .bottom = @as(i32, r.Bottom) + 1 };
}

pub fn small(self: Rect) console.SMALL_RECT {
    return .{ .Left = short(self.left), .Top = short(self.top), .Right = short(self.right - 1), .Bottom = short(self.bottom - 1) };
}

fn short(v: i32) i16 {
    return @intCast(std.math.clamp(v, std.math.minInt(i16), std.math.maxInt(i16)));
}

pub fn isEmpty(self: Rect) bool {
    return self.right <= self.left or self.bottom <= self.top;
}

/// Its first corner alone.
pub fn emptied(self: Rect) Rect {
    return .{ .left = self.left, .top = self.top, .right = self.left, .bottom = self.top };
}

pub fn area(self: Rect) usize {
    if (self.isEmpty()) return 0;
    return @as(usize, @intCast(self.right - self.left)) * @as(usize, @intCast(self.bottom - self.top));
}

pub fn within(self: Rect, other: Rect) Rect {
    return .{ .left = @max(self.left, other.left), .top = @max(self.top, other.top), .right = @min(self.right, other.right), .bottom = @min(self.bottom, other.bottom) };
}

pub fn moved(self: Rect, dx: i32, dy: i32) Rect {
    return .{ .left = self.left + dx, .top = self.top + dy, .right = self.right + dx, .bottom = self.bottom + dy };
}

/// The number of a cell of it, row by row.
pub fn offset(self: Rect, column: i32, row: i32) usize {
    return @as(usize, @intCast(row - self.top)) * @as(usize, @intCast(self.right - self.left)) + @as(usize, @intCast(column - self.left));
}
