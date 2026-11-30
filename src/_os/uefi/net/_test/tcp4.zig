//! Tests: `Tcp4` from one of the rig's peers to a listener on the other
//! (`rig.zig`): connect and accept, a round trip each way, close (#820).

const std = @import("std");
const service_bindings = @import("../service_bindings.zig");
const tcp = @import("../tcp.zig");
const tcp4 = @import("../tcp4.zig");
const rig = @import("rig.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const BootServices = uefi.tables.BootServices;
const Tcp4 = tcp4.Tcp4;
const Sb = service_bindings.Tcp4;

const port = 7007;
const wait_ms = 5000;

/// A TCP4 child of `sb`, configured with `point`.
fn open(bs: *BootServices, sb: *Sb, handle: *uefi.Handle, point: Tcp4.AccessPoint) !*Tcp4 {
    handle.* = try sb.createChild();
    errdefer sb.destroyChild(handle.*) catch {};
    const t = (try bs.handleProtocol(Tcp4, handle.*)) orelse return error.TestUnexpectedResult;
    try t.configure(&.{ .access_point = point });
    return t;
}

/// Sends `bytes` on `from` and receives them on `to`.
fn pass(bs: *BootServices, from: *const Tcp4, to: *const Tcp4, bytes: []const u8) !void {
    var out: [64]u8 = undefined;
    @memcpy(out[0..bytes.len], bytes);
    var tx: tcp.TransmitData = .init(out[0..bytes.len]);
    tx.push = true;
    var in: [64]u8 = undefined;
    var rx: tcp.ReceiveData = .init(&in);
    const tx_event = try bs.createEvent(.{}, .{});
    defer bs.closeEvent(tx_event) catch {};
    const rx_event = try bs.createEvent(.{}, .{});
    defer bs.closeEvent(rx_event) catch {};
    var tx_token: tcp.IoToken = .{ .completion = .{ .event = tx_event }, .packet = .{ .tx_data = &tx } };
    var rx_token: tcp.IoToken = .{ .completion = .{ .event = rx_event }, .packet = .{ .rx_data = &rx } };
    try to.receive(&rx_token);
    try from.transmit(&tx_token);
    try rig.waitPolling(bs, "tx", tx_event, .{ from, to }, wait_ms);
    try testing.expectEqual(uefi.Status.success, tx_token.completion.status);
    try rig.waitPolling(bs, "rx", rx_event, .{ from, to }, wait_ms);
    try testing.expectEqual(uefi.Status.success, rx_token.completion.status);
    try testing.expectEqualSlices(u8, bytes, in[0..rx.data_length]);
}

test "UEFI network: Tcp4 connects NIC to NIC and carries data both ways" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const peers = try rig.peersUp(bs);
    const leases = rig.peer_leases;
    const client_sb = (try bs.handleProtocol(Sb, peers[0])) orelse return error.TestUnexpectedResult;
    const server_sb = (try bs.handleProtocol(Sb, peers[1])) orelse return error.TestUnexpectedResult;

    var listener_h: uefi.Handle = undefined;
    const listener = try open(bs, server_sb, &listener_h, .{
        .use_default_address = false,
        .station_address = leases[1].address,
        .subnet_mask = leases[1].mask,
        .station_port = port,
        .active = false,
    });
    defer server_sb.destroyChild(listener_h) catch {};
    defer listener.configure(null) catch {};
    try testing.expectEqual(tcp.State.listen, try listener.state());

    var client_h: uefi.Handle = undefined;
    const client = try open(bs, client_sb, &client_h, .{
        .use_default_address = false,
        .station_address = leases[0].address,
        .subnet_mask = leases[0].mask,
        .remote_address = leases[1].address,
        .remote_port = port,
    });
    defer client_sb.destroyChild(client_h) catch {};
    defer client.configure(null) catch {};

    const accept_event = try bs.createEvent(.{}, .{});
    defer bs.closeEvent(accept_event) catch {};
    var listen_token: tcp.ListenToken = .{ .completion = .{ .event = accept_event } };
    try listener.accept(&listen_token);
    const connect_event = try bs.createEvent(.{}, .{});
    defer bs.closeEvent(connect_event) catch {};
    var connect_token: tcp.ConnectionToken = .{ .completion = .{ .event = connect_event } };
    try client.connect(&connect_token);
    try rig.waitPolling(bs, "connect", connect_event, .{ client, listener }, wait_ms);
    try testing.expectEqual(uefi.Status.success, connect_token.completion.status);
    try rig.waitPolling(bs, "accept", accept_event, .{ client, listener }, wait_ms);
    try testing.expectEqual(uefi.Status.success, listen_token.completion.status);
    const server_h = listen_token.new_child orelse return error.TestUnexpectedResult;
    defer server_sb.destroyChild(server_h) catch {};
    const server = (try bs.handleProtocol(Tcp4, server_h)) orelse return error.TestUnexpectedResult;
    defer server.configure(null) catch {};
    try testing.expectEqual(tcp.State.established, try client.state());
    try testing.expectEqual(tcp.State.established, try server.state());
    const accepted = try server.getConfig();
    try testing.expectEqualSlices(u8, &leases[0].address.address, &accepted.access_point.remote_address.address);

    try pass(bs, client, server, "hello from rstd");
    try pass(bs, server, client, "and back again");

    // the client's graceful close; the server sees the FIN
    const close_event = try bs.createEvent(.{}, .{});
    defer bs.closeEvent(close_event) catch {};
    var close_token: tcp.CloseToken = .{ .completion = .{ .event = close_event } };
    try client.close(&close_token);
    var waited: u32 = 0;
    while (try server.state() != .close_wait) : (waited += 1) {
        if (waited == wait_ms) return error.TestUnexpectedResult;
        try client.poll();
        try server.poll();
        try bs.stall(1000);
    }
    var abort_token: tcp.CloseToken = .{ .completion = .{ .event = try bs.createEvent(.{}, .{}) }, .abort_on_close = true };
    defer bs.closeEvent(abort_token.completion.event) catch {};
    try server.close(&abort_token);
    try rig.waitPolling(bs, "abort", abort_token.completion.event, .{ client, server }, wait_ms);
    try rig.waitPolling(bs, "close", close_event, .{ client, server }, wait_ms);
}
