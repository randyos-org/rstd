//! Tests: `Tcp4` from one of the rig's peers to a listener on the other
//! (`rig.zig`, `tcp_flow.zig`; #820).

const std = @import("std");
const service_bindings = @import("../service_bindings.zig");
const tcp4 = @import("../tcp4.zig");
const rig = @import("rig.zig");
const tcp_flow = @import("tcp_flow.zig");

const uefi = std.os.uefi;
const Tcp4 = tcp4.Tcp4;

const port = 7007;

test "UEFI network: Tcp4 connects NIC to NIC and carries data both ways" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const peers = try rig.peersUp(bs);
    const leases = rig.peer_leases;
    try tcp_flow.run(Tcp4, service_bindings.Tcp4, bs, peers[0], peers[1], .{
        .use_default_address = false,
        .station_address = leases[0].address,
        .subnet_mask = leases[0].mask,
        .remote_address = leases[1].address,
        .remote_port = port,
    }, .{
        .use_default_address = false,
        .station_address = leases[1].address,
        .subnet_mask = leases[1].mask,
        .station_port = port,
        .active = false,
    });
}
