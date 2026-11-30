//! Tests: the UEFI rigs' network (QEMU user networking on a virtio NIC,
//! `build/qemu/__root__.zig`): the firmware's stack publishes its service
//! bindings, and DHCP gives the interface an address (#818).

const std = @import("std");
const sysinfo = @import("builtin");
const service_bindings = @import("../service_bindings.zig");
const ip4_config2 = @import("../ip4_config2.zig");
const stack = @import("../stack.zig");

const uefi = std.os.uefi;
const testing = std.testing;
const Ip4Config2 = ip4_config2.Ip4Config2;

/// The rigs' AAVMF drives the NIC but has no network stack (issue #1085).
fn skipWithoutStack() !void {
    if (sysinfo.target.cpu.arch == .aarch64) return error.SkipZigTest;
}

/// The handles with protocol `P`, freed by the caller; none is an error.
fn handles(bs: *uefi.tables.BootServices, comptime P: type) ![]uefi.Handle {
    return (try bs.locateHandleBuffer(.{ .by_protocol = &P.guid })) orelse {
        std.debug.print("no handle has {s}\n", .{@typeName(P)});
        return error.TestUnexpectedResult;
    };
}

test "UEFI network: the stack publishes IPv4 and IPv6, UDP and TCP service bindings" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try skipWithoutStack();
    try stack.connectAll(bs);
    inline for (.{ service_bindings.Ip4, service_bindings.Udp4, service_bindings.Tcp4, service_bindings.Ip6, service_bindings.Udp6, service_bindings.Tcp6 }) |P| {
        const hs = try handles(bs, P);
        defer bs.freePool(@ptrCast(hs.ptr)) catch {};
        try testing.expect(hs.len >= 1);
    }
}

test "UEFI network: DHCP gives the interface QEMU's user-network address" {
    const bs = uefi.system_table.boot_services orelse return error.SkipZigTest;
    try skipWithoutStack();
    try stack.connectAll(bs);
    const hs = try handles(bs, Ip4Config2);
    defer bs.freePool(@ptrCast(hs.ptr)) catch {};
    const cfg = (try bs.handleProtocol(Ip4Config2, hs[0])) orelse return error.TestUnexpectedResult;
    try cfg.setPolicy(.dhcp);
    try testing.expectEqual(Ip4Config2.Policy.dhcp, try cfg.getPolicy());
    var buf: [1024]u8 align(@alignOf(Ip4Config2.InterfaceInfo)) = undefined;
    // QEMU's DHCP answers in well under a second; 20 s before giving up
    var tries: usize = 0;
    const info = while (tries < 200) : (tries += 1) {
        const i = try cfg.interfaceInfo(&buf);
        if (!std.mem.allEqual(u8, &i.station_address.address, 0)) break i;
        try bs.stall(100_000);
    } else {
        std.debug.print("no address from DHCP in 20 s\n", .{});
        return error.TestUnexpectedResult;
    };
    // user networking hands out 10.0.2.15 on 10.0.2.0/24
    try testing.expectEqualSlices(u8, &.{ 10, 0, 2, 15 }, &info.station_address.address);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 0 }, &info.subnet_mask.address);
}
