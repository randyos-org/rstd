//! The programs attached to a console, in the order they came. Used with
//! the screen's lock held. Learned from microsoft/terminal's
//! `src/server/ProcessList.cpp`.
const std = @import("std");

const Clients = @This();
const Buffer = @import("Buffer.zig");
const Allocator = std.mem.Allocator;

list: std.ArrayList(Client) = .empty,
last: usize = 0,

const Client = struct {
    /// The server's number for it.
    number: usize,
    process_id: u32,
    /// The group of processes it was started in; that of the first one's ID.
    group: u32,
    shim: Shim = .none,
    /// Whether it may do what `policy` guards.
    trusted: bool = false,
    /// The screen buffer its own output is.
    buffer: Buffer.Number = Buffer.main,
};

/// Programs whose way to clear the screen is known by what they ask for.
pub const Shim = enum { none, cmd, powershell };

pub fn deinit(self: *Clients, gpa: Allocator) void {
    self.list.deinit(gpa);
}

/// The number of the new one, from 1.
pub fn add(self: *Clients, gpa: Allocator, process_id: u32, group: u32, exe: []const u16) Allocator.Error!usize {
    try self.list.append(gpa, .{ .number = self.last + 1, .process_id = process_id, .group = group, .shim = shimFor(exe) });
    self.last += 1;
    return self.last;
}

fn shimFor(exe: []const u16) Shim {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    if (std.os.windows.eqlIgnoreCaseWtf16(exe, L("cmd.exe"))) return .cmd;
    return if (std.os.windows.eqlIgnoreCaseWtf16(exe, L("powershell.exe"))) .powershell else .none;
}

pub fn shimOf(self: *const Clients, number: usize) Shim {
    for (self.list.items) |client| if (client.number == number) return client.shim;
    return .none;
}

pub fn trusts(self: *const Clients, number: usize) bool {
    for (self.list.items) |client| if (client.number == number) return client.trusted;
    return false;
}

pub fn remove(self: *Clients, number: usize) ?Client {
    for (self.list.items, 0..) |client, i| {
        if (client.number != number) continue;
        return self.list.orderedRemove(i);
    }
    return null;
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
    const first = try c.add(gpa, 10, 10, &.{});
    _ = try c.add(gpa, 11, 10, &.{});
    _ = try c.add(gpa, 12, 12, &.{});
    var out: [4]u32 = undefined;
    try std.testing.expectEqualSlices(u32, &.{ 12, 11, 10 }, out[0..c.ids(0, &out)]);
    try std.testing.expectEqualSlices(u32, &.{ 11, 10 }, out[0..c.ids(10, &out)]);
    _ = c.remove(first);
    try std.testing.expect(!c.hasProcess(10) and c.hasGroup(10));
    try std.testing.expectEqual(2, c.ids(0, &out));
    try std.testing.expectEqual(4, try c.add(gpa, 13, 10, &.{}));
}
