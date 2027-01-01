//! The lines a program has read in line mode, for the keys that bring one
//! back. Learned from microsoft/terminal's `src/host/history.cpp`.
const std = @import("std");

const History = @This();
const Allocator = std.mem.Allocator;

/// The program's name, by which another run of it finds them again.
exe: std.ArrayList(u16) = .empty,
/// The number of the client whose they are; null once it is gone.
client: ?usize = null,
/// The oldest first.
lines: std.ArrayList([]u16) = .empty,
max: usize,
/// The line shown last, or -1. It may be past what there is.
last: isize = -1,
/// Whether none was shown since a line was entered: the last one comes
/// first, not the one before it.
fresh: bool = false,

pub fn deinit(self: *History, gpa: Allocator) void {
    self.empty(gpa);
    self.lines.deinit(gpa);
    self.exe.deinit(gpa);
}

pub fn empty(self: *History, gpa: Allocator) void {
    for (self.lines.items) |l| gpa.free(l);
    self.lines.clearRetainingCapacity();
    self.last = -1;
    self.fresh = true;
}

/// For another program, unless it is that program's already.
pub fn give(self: *History, gpa: Allocator, exe: []const u16, client: usize) Allocator.Error!void {
    if (!self.isOf(exe)) {
        self.empty(gpa);
        self.exe.clearRetainingCapacity();
        try self.exe.appendSlice(gpa, exe);
    }
    self.client = client;
}

pub fn isOf(self: *const History, exe: []const u16) bool {
    return std.os.windows.eqlIgnoreCaseWtf16(self.exe.items, exe);
}

pub fn setMax(self: *History, gpa: Allocator, max: usize) void {
    if (max == self.max) return;
    while (self.lines.items.len > max) gpa.free(self.lines.pop().?);
    self.max = max;
    self.reset();
}

fn end(self: *const History) isize {
    return @as(isize, @intCast(self.lines.items.len)) - 1;
}

fn reset(self: *History) void {
    self.last = self.end();
    self.fresh = true;
}

/// Adds a line that was entered, but not the last one again. With `once`,
/// one there already is moved to the end.
pub fn add(self: *History, gpa: Allocator, line: []const u16, once: bool) Allocator.Error!void {
    if (line.len == 0 or self.max == 0) return;
    defer self.fresh = true;
    if (self.lines.getLastOrNull()) |l| if (std.mem.eql(u16, l, line)) return;
    if (once) if (self.find(line, true)) |i| self.remove(gpa, i);
    const new = try gpa.dupe(u16, line);
    errdefer gpa.free(new);
    if (self.lines.items.len >= self.max) {
        gpa.free(self.lines.orderedRemove(0));
        self.last -= 1;
    }
    try self.lines.append(gpa, new);
    // going on from the line shown last, where it was entered as it was
    if (self.last < 0 or !std.mem.eql(u16, self.lines.items[@intCast(self.last)], line)) self.reset();
}

fn remove(self: *History, gpa: Allocator, i: usize) void {
    gpa.free(self.lines.orderedRemove(i));
    if (self.last == i) self.last = -1 else if (self.last > i) self.last -= 1;
}

pub fn atFirst(self: *const History) bool {
    return !self.fresh and self.last == 0;
}

pub fn atLast(self: *const History) bool {
    return self.last == self.end();
}

/// The line shown last.
pub fn current(self: *const History) []const u16 {
    return if (self.last < 0 or self.last > self.end()) &.{} else self.lines.items[@intCast(self.last)];
}

pub fn previous(self: *History) []const u16 {
    const to = if (self.fresh) self.last else self.last - 1;
    self.fresh = false;
    return self.go(to);
}

pub fn next(self: *History) []const u16 {
    return self.go(self.last + 1);
}

/// Shows line `i`, or the nearest there is; empty for none.
pub fn go(self: *History, i: isize) []const u16 {
    self.last = std.math.clamp(i, 0, @max(0, self.end()));
    return self.current();
}

/// The newest line before the one shown last that starts with `text`, or
/// `whole` is it, going round.
pub fn find(self: *History, text: []const u16, whole: bool) ?usize {
    const n = self.lines.items.len;
    if (n == 0) return null;
    var i: usize = @intCast(std.math.clamp(self.last, 0, self.end()));
    if (self.fresh) self.fresh = false else i = (i + n - 1) % n;
    if (text.len == 0) return i;
    for (0..n) |_| {
        const line = self.lines.items[i];
        if (std.mem.startsWith(u16, line, text) and (!whole or line.len == text.len)) return i;
        i = (i + n - 1) % n;
    }
    return null;
}
