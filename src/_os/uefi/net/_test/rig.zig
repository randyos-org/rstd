//! What the UEFI network tests share. The rigs give the guest a NIC on
//! QEMU's user network and two peers on a hub of their own
//! (`build/qemu/__root__.zig`), so a test can talk from one to the other;
//! the user network would answer their TCP itself.

const std = @import("std");
const sysinfo = @import("builtin");
const stack = @import("../stack.zig");

const uefi = std.os.uefi;
const BootServices = uefi.tables.BootServices;

/// The NICs' hardware addresses, as the rigs set them.
pub const user_mac = [6]u8{ 0x52, 0x54, 0x00, 0x12, 0x34, 0x56 };
pub const peer_macs = [2][6]u8{
    .{ 0x52, 0x54, 0x00, 0x72, 0x00, 0x01 },
    .{ 0x52, 0x54, 0x00, 0x72, 0x00, 0x02 },
};

/// The peers' static addresses.
pub const peer_leases = [2]stack.Lease{
    .{ .address = .{ .address = .{ 192, 168, 72, 1 } }, .mask = .{ .address = .{ 255, 255, 255, 0 } } },
    .{ .address = .{ .address = .{ 192, 168, 72, 2 } }, .mask = .{ .address = .{ 255, 255, 255, 0 } } },
};

/// The rigs' AAVMF drives the NIC but has no network stack (issue #1085).
pub fn skipWithoutStack() !void {
    if (sysinfo.target.cpu.arch == .aarch64) return error.SkipZigTest;
}

/// The handles with protocol `P`, freed by the caller; none is an error.
pub fn handles(bs: *BootServices, comptime P: type) ![]uefi.Handle {
    return (try bs.locateHandleBuffer(.{ .by_protocol = &P.guid })) orelse {
        std.debug.print("no handle has {s}\n", .{@typeName(P)});
        return error.TestUnexpectedResult;
    };
}

/// The user network's interface, up on DHCP.
pub fn userUp(bs: *BootServices, lease: *stack.Lease) !uefi.Handle {
    try stack.connectAll(bs);
    const h = try stack.interfaceByMac(bs, user_mac);
    // QEMU's DHCP answers in well under a second
    lease.* = try stack.dhcp4(bs, h, 20_000);
    return h;
}

/// The peers' interfaces, up on their static addresses.
pub fn peersUp(bs: *BootServices) ![2]uefi.Handle {
    try stack.connectAll(bs);
    var hs: [2]uefi.Handle = undefined;
    for (&hs, peer_macs, peer_leases) |*h, mac, lease| {
        h.* = try stack.interfaceByMac(bs, mac);
        try stack.static4(bs, h.*, lease, 5000);
    }
    return hs;
}

/// Polls each of `pollers` until `event` signals, up to `timeout_ms`;
/// `what` names the wait if it times out.
pub fn waitPolling(bs: *BootServices, what: []const u8, event: uefi.Event, pollers: anytype, timeout_ms: u32) !void {
    var waited: u32 = 0;
    while (waited <= timeout_ms) : (waited += 1) {
        inline for (pollers) |p| try p.poll();
        if (try bs.checkEvent(event)) return;
        try bs.stall(1000);
    }
    std.debug.print("{s}: nothing in {d} ms\n", .{ what, timeout_ms });
    return error.TestUnexpectedResult;
}
