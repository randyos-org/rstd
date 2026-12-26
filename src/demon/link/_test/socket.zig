//! Tests: a stream shut down on this side has simply ended.

const std = @import("std");
const sysinfo = @import("builtin");
const abort = @import("../abort.zig").abort;
const socket = @import("../socket.zig");

const testing = std.testing;
const Io = std.Io;

const Pair = struct {
    listener: Io.net.Server,
    a: Io.net.Stream,
    b: Io.net.Stream,

    fn open() !Pair {
        const io = testing.io;
        var listener = try (try Io.net.IpAddress.parseIp4("127.0.0.1", 0)).listen(io, .{});
        errdefer listener.deinit(io);
        const a = try listener.socket.address.connect(io, .{ .mode = .stream });
        errdefer a.close(io);
        return .{ .listener = listener, .a = a, .b = try listener.accept(io) };
    }

    fn close(p: *Pair) void {
        p.a.close(testing.io);
        p.b.close(testing.io);
        p.listener.deinit(testing.io);
    }
};

test "demon link socket: what is written is read, over the buffers and past them" {
    const io = testing.io;
    var p: Pair = try .open();
    defer p.close();
    var out_buf: [16]u8 = undefined;
    var in_buf: [32]u8 = undefined;
    var out: socket.Writer = .init(p.a, io, &out_buf);
    var in: socket.Reader = .init(p.b, io, &in_buf);
    var sent: [5000]u8 = undefined;
    for (&sent, 0..) |*b, i| b.* = @truncate(i *% 13);
    for ([_]usize{ 3, 0, 20, 4977 }) |n| try out.interface.writeAll(sent[0..n]);
    try out.interface.splatByteAll(0x55, 40);
    try out.interface.flush();
    var got: [5040]u8 = undefined;
    try in.interface.readSliceAll(got[0..2]);
    try in.interface.readSliceAll(got[2..]);
    var want: [5040]u8 = @splat(0x55);
    @memcpy(want[0..3], sent[0..3]);
    @memcpy(want[3..23], sent[0..20]);
    @memcpy(want[23..5000], sent[0..4977]);
    try testing.expectEqualSlices(u8, &want, &got);
    // the other side ends it
    try p.a.shutdown(io, .send);
    try testing.expectError(error.EndOfStream, in.interface.readSliceAll(got[0..1]));
}

test "demon link socket: one shut down here is at its end for reads, and not written to" {
    const io = testing.io;
    var p: Pair = try .open();
    defer p.close();
    var in: socket.Reader = .init(p.a, io, &.{});
    var out: socket.Writer = .init(p.a, io, &.{});
    try p.a.shutdown(io, .both);
    var b: [1]u8 = undefined;
    try testing.expectError(error.EndOfStream, in.interface.readSliceAll(&b));
    // elsewhere the write may raise a signal
    if (sysinfo.target.os.tag != .windows) return;
    try testing.expectError(error.WriteFailed, out.interface.writeAll("x"));
}

test "demon link socket: a read that waits ends with the connection" {
    const io = testing.io;
    var p: Pair = try .open();
    defer p.close();
    var failed: bool = false;
    var t: std.Thread = try .spawn(.{}, waitOn, .{ p.a, &failed });
    try io.sleep(.fromMilliseconds(50), .awake);
    abort(io, p.a);
    t.join();
    try testing.expect(failed);
}

fn waitOn(stream: Io.net.Stream, failed: *bool) void {
    var in: socket.Reader = .init(stream, testing.io, &.{});
    var b: [1]u8 = undefined;
    if (in.interface.readSliceAll(&b)) |_| {} else |_| failed.* = true;
}
