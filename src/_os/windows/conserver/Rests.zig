//! What is left of a line that a read had no room for, by the handle it was
//! read from: the next read of it gives that first. Learned from
//! microsoft/terminal's `src/host/inputReadHandleData.cpp`.
const std = @import("std");
const Input = @import("Input.zig");

const Rests = @This();
const Allocator = std.mem.Allocator;

list: std.ArrayList(Rest) = .empty,

pub const Rest = struct {
    object: usize,
    client: usize,
    units: std.ArrayList(u16),

    /// Characters into `out`, as units or as bytes of the input's code page:
    /// how many bytes. Not past the end of a line.
    pub fn take(self: *Rest, in: *Input, out: []u8, unicode: bool) usize {
        const step: usize = if (unicode) 2 else 1;
        var n: usize = if (unicode) 0 else in.takeRest(out);
        var i: usize = 0;
        while (i < self.units.items.len and out.len - n >= step) {
            const len = Input.characterLen(self.units.items[i..], unicode);
            n += in.put(out[n..], self.units.items[i..][0..len], unicode);
            i += len;
            if (self.units.items[i - 1] == '\n') break;
        }
        self.units.replaceRangeAssumeCapacity(0, i, &.{});
        return n;
    }
};

pub fn deinit(self: *Rests, gpa: Allocator) void {
    for (self.list.items) |*r| r.units.deinit(gpa);
    self.list.deinit(gpa);
}

pub fn of(self: *Rests, object: usize) ?*Rest {
    for (self.list.items) |*r| if (r.object == object) return r;
    return null;
}

pub fn add(self: *Rests, gpa: Allocator, object: usize, client: usize, text: []const u16) Allocator.Error!*Rest {
    try self.list.ensureUnusedCapacity(gpa, 1);
    var units: std.ArrayList(u16) = .empty;
    try units.appendSlice(gpa, text);
    self.list.appendAssumeCapacity(.{ .object = object, .client = client, .units = units });
    return &self.list.items[self.list.items.len - 1];
}

pub fn remove(self: *Rests, gpa: Allocator, object: usize) void {
    var i: usize = 0;
    while (i < self.list.items.len) {
        if (self.list.items[i].object == object) self.drop(gpa, i) else i += 1;
    }
}

/// The client is gone, and its handles with it.
pub fn removeClient(self: *Rests, gpa: Allocator, client: usize) void {
    var i: usize = 0;
    while (i < self.list.items.len) {
        if (self.list.items[i].client == client) self.drop(gpa, i) else i += 1;
    }
}

fn drop(self: *Rests, gpa: Allocator, i: usize) void {
    self.list.items[i].units.deinit(gpa);
    _ = self.list.swapRemove(i);
}
