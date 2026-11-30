//! Tests: `Udp4` against QEMU's user network, whose TFTP server on the
//! gateway (10.0.2.2:69) answers any read request, with an error packet
//! when the rig shares no folder (#819).

const std = @import("std");
const service_bindings = @import("../service_bindings.zig");
const stack = @import("../stack.zig");
const udp4 = @import("../udp4.zig");
const rig = @import("rig.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const Udp4 = udp4.Udp4;

const gateway: uefi.Ipv4Address = .{ .address = .{ 10, 0, 2, 2 } };
const tftp_port = 69;

test "UEFI network: Udp4 sends a TFTP read request and receives the answer" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    try stack.connectAll(bs);
    _ = try stack.dhcp4(bs, 20_000);

    const sbs = try rig.handles(bs, service_bindings.Udp4);
    defer bs.freePool(@ptrCast(sbs.ptr)) catch {};
    const sb = (try bs.handleProtocol(service_bindings.Udp4, sbs[0])) orelse return error.TestUnexpectedResult;
    const child = try sb.createChild();
    defer sb.destroyChild(child) catch {};
    const udp = (try bs.handleProtocol(Udp4, child)) orelse return error.TestUnexpectedResult;

    try udp.configure(&.{ .remote_address = gateway });
    defer udp.configure(null) catch {};
    const config = try udp.getConfig();
    try testing.expectEqualSlices(u8, &gateway.address, &config.remote_address.address);

    // RRQ: opcode 1, file name, mode
    var request = "\x00\x01rstd\x00octet\x00".*;
    var session: Udp4.SessionData = .{
        .source_address = .{ .address = @splat(0) },
        .source_port = 0,
        .destination_address = gateway,
        .destination_port = tftp_port,
    };
    var tx: Udp4.TransmitData = .{
        .session = &session,
        .data_length = request.len,
        .fragment = .{ .fragment_length = request.len, .fragment_buffer = &request },
    };
    const tx_event = try bs.createEvent(.{}, .{});
    defer bs.closeEvent(tx_event) catch {};
    var tx_token: Udp4.CompletionToken = .{ .event = tx_event, .packet = .{ .tx_data = &tx } };

    const rx_event = try bs.createEvent(.{}, .{});
    defer bs.closeEvent(rx_event) catch {};
    var rx_token: Udp4.CompletionToken = .{ .event = rx_event, .packet = .{ .rx_data = null } };
    try udp.receive(&rx_token);
    defer udp.cancel(null) catch {};

    try udp.transmit(&tx_token);
    try rig.waitPolling(bs, tx_event, udp, 5000);
    try testing.expectEqual(uefi.Status.success, tx_token.status);

    try rig.waitPolling(bs, rx_event, udp, 5000);
    try testing.expectEqual(uefi.Status.success, rx_token.status);
    const rx = rx_token.packet.rx_data orelse return error.TestUnexpectedResult;
    defer bs.signalEvent(rx.recycle_signal) catch {};
    try testing.expectEqualSlices(u8, &gateway.address, &rx.session.source_address.address);
    try testing.expectEqual(@as(u16, tftp_port), rx.session.source_port);
    var answer: [512]u8 = undefined;
    var len: usize = 0;
    for (rx.fragments()) |f| {
        const n = @min(f.fragment_length, answer.len - len);
        @memcpy(answer[len..][0..n], f.fragment_buffer[0..n]);
        len += n;
    }
    try testing.expectEqual(@as(usize, rx.data_length), len);
    // ERROR: opcode 5
    try testing.expect(len >= 4);
    try testing.expectEqualSlices(u8, &.{ 0, 5 }, answer[0..2]);
}
