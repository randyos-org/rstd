//! Tests: the UEFI `Io`'s TCP between the rig's peer NICs
//! (`net/_test/rig.zig`), over IPv4 and IPv6 (#822).

const std = @import("std");
const uefi_io = @import("../__root__.zig");
const iface = @import("../net/iface.zig");
const stack = @import("../../net/stack.zig");
const rig = @import("../../net/_test/rig.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const net = std.Io.net;

/// Listens on `server`, connects to `connect_to` from `client_local`'s
/// host, and talks both ways.
fn talk(server: net.IpAddress, connect_to: net.IpAddress, client_local: net.IpAddress) !void {
    const io = uefi_io.io_inst;
    var listener = try server.listen(io, .{});
    defer listener.deinit(io);
    try testing.expectEqual(server.getPort(), listener.socket.address.getPort());

    const client = try connect_to.connect(io, .{ .mode = .stream, .timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } } });
    var client_open = true;
    defer if (client_open) client.close(io);
    try expectHost(client_local, client.socket.address);
    const conn = try listener.accept(io);
    defer conn.close(io);
    try expectHost(client_local, conn.socket.address);

    var cw_buf: [64]u8 = undefined;
    var cw = client.writer(io, &cw_buf);
    try cw.interface.writeAll("ping from the client");
    try cw.interface.flush();
    var sr_buf: [64]u8 = undefined;
    var sr = conn.reader(io, &sr_buf);
    try testing.expectEqualStrings("ping from the client", try sr.interface.take(20));

    var sw_buf: [64]u8 = undefined;
    var sw = conn.writer(io, &sw_buf);
    try sw.interface.writeAll("pong");
    try sw.interface.flush();
    var cr_buf: [64]u8 = undefined;
    var cr = client.reader(io, &cr_buf);
    try testing.expectEqualStrings("pong", try cr.interface.take(4));

    // the client's FIN ends the server's stream
    try client.shutdown(io, .send);
    try testing.expectError(error.EndOfStream, sr.interface.takeByte());
    client.close(io);
    client_open = false;
}

fn expectHost(want: net.IpAddress, got: net.IpAddress) !void {
    switch (want) {
        .ip4 => |w| try testing.expectEqualSlices(u8, &w.bytes, &got.ip4.bytes),
        .ip6 => |w| try testing.expectEqualSlices(u8, &w.bytes, &got.ip6.bytes),
    }
}

test "UEFI Io: TCP over IPv4 between the rig's peers" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    _ = try rig.peersUp(bs);
    const a = rig.peer_leases[0].address.address;
    const b = rig.peer_leases[1].address.address;
    const server: net.IpAddress = .{ .ip4 = .{ .bytes = b, .port = 7010 } };
    try talk(server, server, .{ .ip4 = .{ .bytes = a, .port = 0 } });
}

test "UEFI Io: TCP over IPv6 link-local addresses between the rig's peers" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const peers = try rig.peersUp(bs);
    const a = try stack.linkLocal6(bs, peers[0], 10_000);
    const b = try stack.linkLocal6(bs, peers[1], 10_000);
    const server: net.IpAddress = .{ .ip6 = .{ .bytes = b.address, .port = 7011, .interface = .{ .index = iface.indexOf(peers[1]) } } };
    // a link-local destination's scope is the interface it leaves by
    const connect_to: net.IpAddress = .{ .ip6 = .{ .bytes = b.address, .port = 7011, .interface = .{ .index = iface.indexOf(peers[0]) } } };
    try talk(server, connect_to, .{ .ip6 = .{ .bytes = a.address, .port = 0 } });
}

test "UEFI Io: TCP to a port nothing listens on is refused" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    _ = try rig.peersUp(bs);
    const io = uefi_io.io_inst;
    const closed: net.IpAddress = .{ .ip4 = .{ .bytes = rig.peer_leases[1].address.address, .port = 7012 } };
    // edk2 answers with a reset only where a TCP instance is bound, so a
    // listener on another port
    const other: net.IpAddress = .{ .ip4 = .{ .bytes = rig.peer_leases[1].address.address, .port = 7013 } };
    var listener = try other.listen(io, .{});
    defer listener.deinit(io);
    try testing.expectError(error.ConnectionRefused, closed.connect(io, .{ .mode = .stream, .timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } } }));
}
