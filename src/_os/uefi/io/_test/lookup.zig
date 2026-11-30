//! Tests: the UEFI `Io`'s `netLookup`: numeric addresses, and names over
//! DNS4 and DNS6 from a server on one of the rig's peers
//! (`net/_test/dns_responder.zig`) that the other is set to ask (#824).

const std = @import("std");
const uefi_io = @import("../__root__.zig");
const stack = @import("../../net/stack.zig");
const ip4_config2 = @import("../../net/ip4_config2.zig");
const ip6_config = @import("../../net/ip6_config.zig");
const rig = @import("../../net/_test/rig.zig");
const dns_responder = @import("../../net/_test/dns_responder.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const net = std.Io.net;
const HostName = net.HostName;

/// What `name` resolves to, up to `out.len` addresses; the rest dropped.
fn resolve(name: []const u8, family: ?net.IpAddress.Family, out: []net.IpAddress) ![]net.IpAddress {
    const io = uefi_io.io_inst;
    var buf: [8]HostName.LookupResult = undefined;
    var queue: std.Io.Queue(HostName.LookupResult) = .init(&buf);
    var canonical: [HostName.max_len]u8 = undefined;
    try HostName.lookup(try .init(name), io, &queue, .{ .port = 80, .family = family, .canonical_name_buffer = &canonical });
    var n: usize = 0;
    var named = false;
    while (queue.getOne(io)) |r| switch (r) {
        .address => |a| if (n < out.len) {
            out[n] = a;
            n += 1;
        },
        .canonical_name => |c| {
            try testing.expectEqualStrings(name, c.bytes);
            named = true;
        },
    } else |e| switch (e) {
        error.Closed => {},
        else => return e,
    }
    try testing.expect(named);
    return out[0..n];
}

test "UEFI Io: netLookup takes a numeric address as it is" {
    var out: [4]net.IpAddress = undefined;
    const v4 = try resolve("192.0.2.7", null, &out);
    try testing.expectEqual(@as(usize, 1), v4.len);
    try testing.expectEqualSlices(u8, &.{ 192, 0, 2, 7 }, &v4[0].ip4.bytes);
    try testing.expectEqual(@as(u16, 80), v4[0].ip4.port);
    try testing.expectError(error.UnknownHostName, resolve("192.0.2.7", .ip6, &out));
}

test "UEFI Io: netLookup resolves a name over DNS4" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const peers = try rig.peersUp(bs);
    const server = rig.peer_leases[1].address;
    const cfg = (try bs.handleProtocol(ip4_config2.Ip4Config2, peers[0])) orelse return error.TestUnexpectedResult;
    try cfg.setDnsServers(&.{server});
    defer cfg.setDnsServers(&.{}) catch {};
    var responder: dns_responder.Responder(.ip4) = undefined;
    try responder.start(bs, peers[1], server.address, .{ 192, 0, 2, 10 });
    defer responder.stop();

    var out: [4]net.IpAddress = undefined;
    const got = try resolve("rstd.test", .ip4, &out);
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqualSlices(u8, &.{ 192, 0, 2, 10 }, &got[0].ip4.bytes);
    try testing.expect(responder.answered >= 1);
}

test "UEFI Io: netLookup resolves a name over DNS6" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const peers = try rig.peersUp(bs);
    const server = try stack.linkLocal6(bs, peers[1], 10_000);
    const cfg = (try bs.handleProtocol(ip6_config.Ip6Config, peers[0])) orelse return error.TestUnexpectedResult;
    try cfg.setDnsServers(&.{server});
    defer cfg.setDnsServers(&.{}) catch {};
    var responder: dns_responder.Responder(.ip6) = undefined;
    const answer = [16]u8{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10 };
    try responder.start(bs, peers[1], server.address, answer);
    defer responder.stop();

    var out: [4]net.IpAddress = undefined;
    const got = try resolve("rstd.test", .ip6, &out);
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqualSlices(u8, &answer, &got[0].ip6.bytes);
    try testing.expect(responder.answered >= 1);
}
