//! Tests: the UEFI rigs' network (`rig.zig`): the firmware's stack
//! publishes its service bindings, DHCP gives the user network's interface
//! an address (#818), and the peers take static ones (#820).

const std = @import("std");
const service_bindings = @import("../service_bindings.zig");
const ip4_config2 = @import("../ip4_config2.zig");
const stack = @import("../stack.zig");
const rig = @import("rig.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const Ip4Config2 = ip4_config2.Ip4Config2;

test "UEFI network: the stack publishes IPv4 and IPv6, UDP and TCP service bindings" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    try stack.connectAll(bs);
    inline for (.{ service_bindings.Ip4, service_bindings.Udp4, service_bindings.Tcp4, service_bindings.Ip6, service_bindings.Udp6, service_bindings.Tcp6 }) |P| {
        const hs = try rig.handles(bs, P);
        defer bs.freePool(@ptrCast(hs.ptr)) catch {};
        try testing.expectEqual(@as(usize, 3), hs.len);
    }
}

test "UEFI network: DHCP gives the interface QEMU's user-network address" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    var lease: stack.Lease = undefined;
    const h = try rig.userUp(bs, &lease);
    const cfg = (try bs.handleProtocol(Ip4Config2, h)) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(Ip4Config2.Policy.dhcp, try cfg.getPolicy());
    // user networking hands out 10.0.2.15 on 10.0.2.0/24
    try testing.expectEqualSlices(u8, &.{ 10, 0, 2, 15 }, &lease.address.address);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 0 }, &lease.mask.address);
}

test "UEFI network: the peers take static addresses" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try rig.skipWithoutStack();
    const hs = try rig.peersUp(bs);
    for (hs) |h| {
        const cfg = (try bs.handleProtocol(Ip4Config2, h)) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(Ip4Config2.Policy.static, try cfg.getPolicy());
    }
}
