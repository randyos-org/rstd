//! The TCP tests' flow, the same over TCP4 and TCP6: a listener on one of
//! the rig's peers, a client on the other; connect and accept, a round
//! trip each way, a graceful close the server sees, then an abort.

const std = @import("std");
const tcp = @import("../tcp.zig");
const rig = @import("rig.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const BootServices = uefi.tables.BootServices;

const wait_ms = 5000;

/// `P` is `Tcp4` or `Tcp6`, `Sb` its service binding; the peers'
/// interfaces are `client_if` and `server_if`.
pub fn run(comptime P: type, comptime Sb: type, bs: *BootServices, client_if: uefi.Handle, server_if: uefi.Handle, client_point: P.AccessPoint, server_point: P.AccessPoint) !void {
    const client_sb = (try bs.handleProtocol(Sb, client_if)) orelse return error.TestUnexpectedResult;
    const server_sb = (try bs.handleProtocol(Sb, server_if)) orelse return error.TestUnexpectedResult;

    var listener_h: uefi.Handle = undefined;
    const listener = try open(P, Sb, bs, server_sb, &listener_h, server_point);
    defer server_sb.destroyChild(listener_h) catch {};
    defer listener.configure(null) catch {};
    try testing.expectEqual(tcp.State.listen, try listener.state());

    var client_h: uefi.Handle = undefined;
    const client = try open(P, Sb, bs, client_sb, &client_h, client_point);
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
    const server = (try bs.handleProtocol(P, server_h)) orelse return error.TestUnexpectedResult;
    defer server.configure(null) catch {};
    try testing.expectEqual(tcp.State.established, try client.state());
    try testing.expectEqual(tcp.State.established, try server.state());
    const accepted = try server.getConfig();
    const client_config = try client.getConfig();
    try testing.expectEqualSlices(u8, &client_config.access_point.station_address.address, &accepted.access_point.remote_address.address);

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

/// A child of `sb`, configured with `point`.
fn open(comptime P: type, comptime Sb: type, bs: *BootServices, sb: *Sb, handle: *uefi.Handle, point: P.AccessPoint) !*P {
    handle.* = try sb.createChild();
    errdefer sb.destroyChild(handle.*) catch {};
    const t = (try bs.handleProtocol(P, handle.*)) orelse return error.TestUnexpectedResult;
    try t.configure(&.{ .access_point = point });
    return t;
}

/// Sends `bytes` on `from` and receives them on `to`.
fn pass(bs: *BootServices, from: anytype, to: anytype, bytes: []const u8) !void {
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
