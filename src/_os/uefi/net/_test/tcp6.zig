//! Tests: `Tcp6` from one of the rig's peers to a listener on the other,
//! over their link-local addresses (`rig.zig`, `tcp_flow.zig`; #821).

const std = @import("std");
const service_bindings = @import("../service_bindings.zig");
const stack = @import("../stack.zig");
const tcp6 = @import("../tcp6.zig");
const rig = @import("rig.zig");
const tcp_flow = @import("tcp_flow.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const Tcp6 = tcp6.Tcp6;

const port = 7008;

test "UEFI network: Tcp6 connects NIC to NIC and carries data both ways" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const peers = try rig.peersUp(bs);
    var addresses: [2]uefi.Ipv6Address = undefined;
    for (&addresses, peers) |*a, p| {
        // duplicate address detection takes about a second
        a.* = try stack.linkLocal6(bs, p, 10_000);
        try testing.expectEqualSlices(u8, &.{ 0xfe, 0x80 }, a.address[0..2]);
    }
    try tcp_flow.run(Tcp6, service_bindings.Tcp6, bs, peers[0], peers[1], .{
        .station_address = addresses[0],
        .remote_address = addresses[1],
        .remote_port = port,
    }, .{
        .station_address = addresses[1],
        .station_port = port,
        .active = false,
    });
}
