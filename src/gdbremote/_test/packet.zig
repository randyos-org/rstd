const std = @import("std");
const packet = @import("../packet.zig");

const testing = std.testing;

fn expectItems(bytes: []const u8, want: []const packet.Item) !void {
    var in: std.Io.Reader = .fixed(bytes);
    var r: packet.Reader = .{};
    defer r.deinit(testing.allocator);
    for (want) |w| {
        const got = try r.next(testing.allocator, &in);
        try testing.expectEqualDeep(w, got);
    }
    try testing.expectError(error.EndOfStream, r.next(testing.allocator, &in));
}

test "gdbremote packet: framing" {
    try expectItems("+$OK#9a-\x03%Stop:T05#99$#00", &.{ .ack, .{ .packet = "OK" }, .nak, .interrupt, .{ .notification = "Stop:T05" }, .{ .packet = "" } });
    // noise between packets, a packet cut off by the next
    try expectItems("ab\n$m12$OK#9a", &.{.{ .packet = "OK" }});
    try expectItems("$OK#9b", &.{.bad});
    try expectItems("$OK#zz", &.{.bad});
}

test "gdbremote packet: escapes and runs" {
    // the manual's example: `0* ` is four zeros
    try expectItems("$0* #7a", &.{.{ .packet = "0000" }});
    // a run of nothing, a count too small
    try expectItems("$* #4a", &.{.bad});
    var buf: [600]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var all: [256]u8 = undefined;
    for (&all, 0..) |*c, i| c.* = @intCast(i);
    var body: [300]u8 = undefined;
    var b: std.Io.Writer = .fixed(&body);
    try packet.writeEscaped(&b, &all);
    try testing.expectEqual(packet.escapedLen(&all), b.buffered().len);
    try packet.write(&w, b.buffered());
    try expectItems(w.buffered(), &.{.{ .packet = &all }});
}

test "gdbremote packet: a packet without an end" {
    var in: std.Io.Reader = .fixed("$" ++ @as([40]u8, @splat('a')));
    var r: packet.Reader = .{ .max_len = 16 };
    defer r.deinit(testing.allocator);
    try testing.expectError(error.PacketTooLong, r.next(testing.allocator, &in));
}

test "gdbremote packet: numbers" {
    try testing.expectEqual(0xffffffff80001000, packet.number("ffffffff80001000").?);
    for ([_][]const u8{ "", "-1", "1_0", "0x1", "10000000000000000" }) |t| try testing.expectEqual(null, packet.number(t));
    var buf: [2]u8 = undefined;
    try testing.expectEqualSlices(u8, "\x12\xab", packet.unhex(&buf, "12aB").?);
    for ([_][]const u8{ "1", "xx", "112233" }) |t| try testing.expectEqual(null, packet.unhex(&buf, t));
}
