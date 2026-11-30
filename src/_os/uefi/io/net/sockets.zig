//! The UEFI `Io`'s open sockets: a fixed table from `Socket.Handle`s, apart
//! from the files' fds (`fdtable.zig`), to the protocol instances behind
//! them.

const std = @import("std");
const fdtable = @import("../fdtable.zig");
const tcp = @import("tcp.zig");

const Io = std.Io;
const net = Io.net;

pub const Handle = fdtable.fd_t;
const first: Handle = 64;
const max_sockets = 16;

pub const Entry = union(enum) {
    tcp4: tcp.Conn(.ip4),
    tcp6: tcp.Conn(.ip6),
};

var slots: [max_sockets]?Entry = @splat(null);

/// `entry`'s new handle; `SystemResources` if the table is full.
pub fn alloc(entry: Entry) error{SystemResources}!Handle {
    for (&slots, 0..) |*slot, i| {
        if (slot.* == null) {
            slot.* = entry;
            return first + @as(Handle, @intCast(i));
        }
    }
    return error.SystemResources;
}

pub fn get(h: Handle) ?*Entry {
    if (h < first or h - first >= max_sockets) return null;
    if (slots[@intCast(h - first)]) |*e| return e;
    return null;
}

fn free(h: Handle) void {
    if (h < first or h - first >= max_sockets) return;
    slots[@intCast(h - first)] = null;
}

pub fn netClose(_: ?*anyopaque, sockets: []const net.Socket) void {
    for (sockets) |s| {
        const e = get(s.handle) orelse continue;
        switch (e.*) {
            inline else => |*c| c.close(),
        }
        free(s.handle);
    }
}

pub fn netShutdown(_: ?*anyopaque, h: net.Socket.Handle, how: net.ShutdownHow) net.ShutdownError!void {
    const e = get(h) orelse return error.SocketUnconnected;
    switch (e.*) {
        inline else => |*c| try c.shutdown(how),
    }
}

/// Drop every entry without closing it; the protocols are gone after
/// `exitBootServices()` (`state.stop()`).
pub fn reset() void {
    slots = @splat(null);
}

pub fn accept(o: Io.Operation.NetAccept) Io.Operation.NetAccept.Result {
    const e = get(o.socket_handle) orelse return error.SocketNotListening;
    return switch (e.*) {
        inline else => |*c| c.accept(),
    };
}

pub fn read(o: Io.Operation.NetRead) Io.Operation.NetRead.Result {
    const e = get(o.socket_handle) orelse return error.SocketUnconnected;
    return switch (e.*) {
        inline else => |*c| c.read(o.data),
    };
}

pub fn write(o: Io.Operation.NetWrite) Io.Operation.NetWrite.Result {
    const e = get(o.socket_handle) orelse return error.SocketUnconnected;
    return switch (e.*) {
        inline else => |*c| c.write(o.header, o.data, o.splat),
    };
}
