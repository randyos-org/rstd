//! The console's command histories, one for each program that is attached
//! and some of programs that were. Learned from microsoft/terminal's
//! `src/host/history.cpp`.
const std = @import("std");
const History = @import("History.zig");

const Histories = @This();
const Allocator = std.mem.Allocator;

/// The one used last first.
list: std.ArrayList(*History) = .empty,
/// Lines in a new one.
size: u32 = 50,
/// How many are made before those of ended programs are used again; a
/// program that finds none has none.
count: u32 = 4,
/// `HISTORY_NO_DUP_FLAG`: a line is there once.
once: bool = false,

pub fn deinit(self: *Histories, gpa: Allocator) void {
    for (self.list.items) |h| {
        h.deinit(gpa);
        gpa.destroy(h);
    }
    self.list.deinit(gpa);
}

pub fn of(self: *const Histories, client: usize) ?*History {
    for (self.list.items) |h| if (h.client == client) return h;
    return null;
}

/// That of a program attached now.
pub fn ofExe(self: *const Histories, exe: []const u16) ?*History {
    for (self.list.items) |h| if (h.client != null and h.isOf(exe)) return h;
    return null;
}

/// Gives a client one: that of an earlier run of its program, else a new
/// one, else that of another ended program.
pub fn add(self: *Histories, gpa: Allocator, exe: []const u16, client: usize) Allocator.Error!void {
    const h = self.free(exe) orelse {
        if (self.list.items.len >= self.count) return;
        try self.list.ensureUnusedCapacity(gpa, 1);
        const new = try gpa.create(History);
        errdefer gpa.destroy(new);
        new.* = .{ .max = self.size };
        try new.give(gpa, exe, client);
        self.list.insertAssumeCapacity(0, new);
        return;
    };
    try h.give(gpa, exe, client);
    self.toFront(h);
}

fn free(self: *const Histories, exe: []const u16) ?*History {
    for (self.list.items) |h| if (h.client == null and h.isOf(exe)) return h;
    if (self.list.items.len < self.count) return null;
    // the one used longest ago, an empty one where there is
    var best: ?*History = null;
    for (self.list.items) |h| {
        if (h.client != null) continue;
        const b = best orelse h;
        best = if (h.lines.items.len == 0 or b.lines.items.len != 0) h else b;
    }
    return best;
}

pub fn removeClient(self: *Histories, client: usize) void {
    if (self.of(client)) |h| h.client = null;
}

pub fn toFront(self: *Histories, h: *History) void {
    const i = std.mem.findScalar(*History, self.list.items, h) orelse return;
    std.mem.copyBackwards(*History, self.list.items[1 .. i + 1], self.list.items[0..i]);
    self.list.items[0] = h;
}

/// Other sizes, for those there are too.
pub fn resize(self: *Histories, gpa: Allocator, size: u32, count: u32) void {
    self.size = size;
    self.count = count;
    for (self.list.items) |h| h.setMax(gpa, size);
}

test {
    _ = @import("_test/history.zig");
}
