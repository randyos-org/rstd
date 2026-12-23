//! The programs attached to a console, in the order they came. Used with
//! the screen's lock held. Learned from microsoft/terminal's
//! `src/server/ProcessList.cpp`.
const std = @import("std");

const Clients = @This();
const Allocator = std.mem.Allocator;

list: std.ArrayList(Client) = .empty,
last: usize = 0,

const Client = struct {
    /// The server's number for it.
    number: usize,
    process_id: u32,
    /// The group of processes it was started in; that of the first one's ID.
    group: u32,
};

pub fn deinit(self: *Clients, gpa: Allocator) void {
    self.list.deinit(gpa);
}

/// The number of the new one, from 1.
pub fn add(self: *Clients, gpa: Allocator, process_id: u32, group: u32) Allocator.Error!usize {
    try self.list.append(gpa, .{ .number = self.last + 1, .process_id = process_id, .group = group });
    self.last += 1;
    return self.last;
}

pub fn remove(self: *Clients, number: usize) void {
    for (self.list.items, 0..) |client, i| {
        if (client.number != number) continue;
        _ = self.list.orderedRemove(i);
        return;
    }
}

pub fn hasGroup(self: *const Clients, group: u32) bool {
    for (self.list.items) |client| if (client.group == group) return true;
    return false;
}

pub fn hasProcess(self: *const Clients, id: u32) bool {
    for (self.list.items) |client| if (client.process_id == id) return true;
    return false;
}

/// The IDs of those of `group`, or of all for 0, the newest first: how many
/// `out` got.
pub fn ids(self: *const Clients, group: u32, out: []u32) usize {
    var n: usize = 0;
    var i = self.list.items.len;
    while (i > 0 and n < out.len) {
        i -= 1;
        const client = self.list.items[i];
        if (group != 0 and client.group != group) continue;
        out[n] = client.process_id;
        n += 1;
    }
    return n;
}

test "conserver clients: the newest first, and by group" {
    const gpa = std.testing.allocator;
    var c: Clients = .{};
    defer c.deinit(gpa);
    const first = try c.add(gpa, 10, 10);
    _ = try c.add(gpa, 11, 10);
    _ = try c.add(gpa, 12, 12);
    var out: [4]u32 = undefined;
    try std.testing.expectEqualSlices(u32, &.{ 12, 11, 10 }, out[0..c.ids(0, &out)]);
    try std.testing.expectEqualSlices(u32, &.{ 11, 10 }, out[0..c.ids(10, &out)]);
    c.remove(first);
    try std.testing.expect(!c.hasProcess(10) and c.hasGroup(10));
    try std.testing.expectEqual(2, c.ids(0, &out));
    try std.testing.expectEqual(4, try c.add(gpa, 13, 10));
}
