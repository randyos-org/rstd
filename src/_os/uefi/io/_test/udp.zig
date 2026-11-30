//! Tests: the UEFI `Io`'s UDP between the rig's peer NICs
//! (`net/_test/rig.zig`), over IPv4 and IPv6 (#823).

const std = @import("std");
const uefi_io = @import("../__root__.zig");
const iface = @import("../net/iface.zig");
const stack = @import("../../net/stack.zig");
const rig = @import("../../net/_test/rig.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const net = std.Io.net;

/// Binds `server` and `client`, sends to `send_to` from the client, and
/// answers to where the datagram came from.
fn exchange(server: net.IpAddress, client: net.IpAddress, send_to: net.IpAddress) !void {
    const io = uefi_io.io_inst;
    const s = try server.bind(io, .{ .mode = .dgram });
    defer s.close(io);
    try testing.expectEqual(server.getPort(), s.address.getPort());
    const c = try client.bind(io, .{ .mode = .dgram });
    defer c.close(io);
    // port 0 takes one the driver picks
    try testing.expect(c.address.getPort() != 0);

    try c.send(io, &send_to, "datagram from the client");
    var buf: [64]u8 = undefined;
    const got = try s.receive(io, &buf);
    try testing.expectEqualStrings("datagram from the client", got.data);
    try testing.expect(!got.flags.trunc);
    try testing.expectEqual(c.address.getPort(), got.from.getPort());

    try s.send(io, &got.from, "and an answer");
    var small: [6]u8 = undefined;
    const answer = try c.receive(io, &small);
    try testing.expectEqualStrings("and an", answer.data);
    try testing.expect(answer.flags.trunc);
}

test "UEFI Io: UDP over IPv4 between the rig's peers" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    _ = try rig.peersUp(bs);
    const a = rig.peer_leases[0].address.address;
    const b = rig.peer_leases[1].address.address;
    const server: net.IpAddress = .{ .ip4 = .{ .bytes = b, .port = 7020 } };
    try exchange(server, .{ .ip4 = .{ .bytes = a, .port = 0 } }, server);
}

test "UEFI Io: UDP over IPv6 link-local addresses between the rig's peers" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const peers = try rig.peersUp(bs);
    const a = try stack.linkLocal6(bs, peers[0], 10_000);
    const b = try stack.linkLocal6(bs, peers[1], 10_000);
    const server: net.IpAddress = .{ .ip6 = .{ .bytes = b.address, .port = 7021, .interface = .{ .index = iface.indexOf(peers[1]) } } };
    const client: net.IpAddress = .{ .ip6 = .{ .bytes = a.address, .port = 0, .interface = .{ .index = iface.indexOf(peers[0]) } } };
    try exchange(server, client, server);
}
