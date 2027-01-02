const std = @import("std");
const rstd = @import("rstd");
const frame = rstd.websocket.frame;
const Reader = rstd.websocket.Reader;

const testing = std.testing;
const gpa = testing.allocator;
const key: [4]u8 = .{ 0x37, 0xfa, 0x21, 0x3d };

/// Frames written by `role`'s peer, read by `role` in reads of at most
/// `limit` bytes through a buffer of 16.
const Rig = struct {
    out: std.Io.Writer.Allocating,
    peer_mask: ?[4]u8,

    fn init(role: Reader.Role) Rig {
        return .{ .out = .init(gpa), .peer_mask = if (role == .server) key else null };
    }

    fn deinit(self: *Rig) void {
        self.out.deinit();
    }

    fn put(self: *Rig, op: frame.Opcode, fin: bool, payload: []const u8) !void {
        try frame.write(&self.out.writer, op, fin, payload, self.peer_mask);
    }
};

test "websocket reader: a masked text frame, as RFC 6455's example" {
    // section 5.7: a masked "Hello"
    const bytes = [_]u8{ 0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58 };
    var in: std.Io.Reader = .fixed(&bytes);
    var r: Reader = .{ .role = .server };
    defer r.deinit(gpa);
    try testing.expectEqualStrings("Hello", (try r.next(gpa, &in)).text);

    var rig: Rig = .init(.server);
    defer rig.deinit();
    try rig.put(.text, true, "Hello");
    try testing.expectEqualSlices(u8, &bytes, rig.out.written());
}

test "websocket reader: fragments joined with a ping between, in small reads" {
    var rig: Rig = .init(.client);
    defer rig.deinit();
    try rig.put(.text, false, "Hel");
    try rig.put(.ping, true, "p");
    try rig.put(.continuation, false, "l");
    try rig.put(.continuation, true, "o");
    try rig.put(.binary, true, &.{ 0, 1, 2 });
    var buf: [16]u8 = undefined;
    var t: std.testing.Reader = .init(&buf, &.{.{ .buffer = rig.out.written() }});
    t.artificial_limit = .limited(3);
    var r: Reader = .{ .role = .client };
    defer r.deinit(gpa);
    try testing.expectEqualStrings("p", (try r.next(gpa, &t.interface)).ping);
    try testing.expectEqualStrings("Hello", (try r.next(gpa, &t.interface)).text);
    try testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, (try r.next(gpa, &t.interface)).binary);
    try testing.expectError(error.EndOfStream, r.next(gpa, &t.interface));
}

test "websocket reader: lengths of 16 and 64 bits, masked, larger than the buffer" {
    var rig: Rig = .init(.server);
    defer rig.deinit();
    const big = try gpa.alloc(u8, 200_000);
    defer gpa.free(big);
    for (big, 0..) |*b, i| b.* = @truncate(i *% 7 +% 'a');
    // as text, valid UTF-8
    for (big) |*b| b.* = 'a' + b.* % 26;
    try rig.put(.text, true, big[0..300]);
    try rig.put(.text, true, big);
    const bytes = rig.out.written();
    try testing.expectEqual(126, bytes[1] & 0x7f);
    var buf: [64]u8 = undefined;
    var t: std.testing.Reader = .init(&buf, &.{.{ .buffer = bytes }});
    var r: Reader = .{ .role = .server };
    defer r.deinit(gpa);
    try testing.expectEqualStrings(big[0..300], (try r.next(gpa, &t.interface)).text);
    try testing.expectEqualStrings(big, (try r.next(gpa, &t.interface)).text);
}

test "websocket reader: a close with its code and reason, and one without" {
    var rig: Rig = .init(.client);
    defer rig.deinit();
    try frame.writeClose(&rig.out.writer, frame.close_going_away, "bye", null);
    try frame.writeClose(&rig.out.writer, null, "", null);
    var in: std.Io.Reader = .fixed(rig.out.written());
    var r: Reader = .{ .role = .client };
    defer r.deinit(gpa);
    const c = (try r.next(gpa, &in)).close;
    try testing.expectEqual(frame.close_going_away, c.code);
    try testing.expectEqualStrings("bye", c.reason);
    try testing.expectEqual(null, (try r.next(gpa, &in)).close.code);
}

fn expectRefused(role: Reader.Role, bytes: []const u8, max: usize, want: Reader.Error) !void {
    var in: std.Io.Reader = .fixed(bytes);
    var r: Reader = .{ .role = role, .max_message = max };
    defer r.deinit(gpa);
    while (true) {
        _ = r.next(gpa, &in) catch |err| return testing.expectEqual(want, err);
    }
}

test "websocket reader: frames refused" {
    // unmasked to a server, masked to a client
    try expectRefused(.server, &.{ 0x81, 0x01, 'a' }, 100, error.ProtocolError);
    try expectRefused(.client, &.{ 0x81, 0x81, 1, 2, 3, 4, 'a' }, 100, error.ProtocolError);
    // a reserved bit, an unknown opcode
    try expectRefused(.client, &.{ 0xc1, 0x01, 'a' }, 100, error.ProtocolError);
    try expectRefused(.client, &.{ 0x83, 0x00 }, 100, error.ProtocolError);
    // a continuation first, a new message within one
    try expectRefused(.client, &.{ 0x80, 0x01, 'a' }, 100, error.ProtocolError);
    try expectRefused(.client, &.{ 0x01, 0x01, 'a', 0x81, 0x01, 'b' }, 100, error.ProtocolError);
    // a control frame in fragments, or longer than 125
    try expectRefused(.client, &.{ 0x09, 0x00 }, 100, error.ProtocolError);
    try expectRefused(.client, &.{ 0x89, 0x7e, 0x00, 0x7e }, 100, error.ProtocolError);
    // a close of one byte, of a code not sent
    try expectRefused(.client, &.{ 0x88, 0x01, 0x03 }, 100, error.ProtocolError);
    try expectRefused(.client, &.{ 0x88, 0x02, 0x03, 0xed }, 100, error.ProtocolError);
    // too long, in one frame or joined
    try expectRefused(.client, &.{ 0x81, 0x03, 'a', 'b', 'c' }, 2, error.MessageTooLong);
    try expectRefused(.client, &.{ 0x01, 0x02, 'a', 'b', 0x80, 0x01, 'c' }, 2, error.MessageTooLong);
    // not UTF-8
    try expectRefused(.client, &.{ 0x81, 0x01, 0xff }, 100, error.InvalidUtf8);
    try testing.expectEqual(frame.close_too_big, Reader.closeCode(error.MessageTooLong));
}
