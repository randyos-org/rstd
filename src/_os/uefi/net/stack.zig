//! The firmware's network stack, brought up: OVMF's and AAVMF's boot
//! manager connects only the boot devices, so a NIC's driver and the IP,
//! UDP and TCP drivers above it bind only when asked (#818). An interface
//! is its NIC's handle, which has its config protocols and service
//! bindings.

const std = @import("std");
const ip4_config2 = @import("ip4_config2.zig");
const ip6_config = @import("ip6_config.zig");
const DxeServices = @import("dxe_services.zig").DxeServices;

const uefi = std.os.uefi;
const BootServices = uefi.tables.BootServices;
const Ipv4Address = uefi.Ipv4Address;
const Ip4Config2 = ip4_config2.Ip4Config2;
const Ip6Config = ip6_config.Ip6Config;

/// Connects every handle's drivers, recursively, as the UEFI shell's
/// `connect -r` does; a handle no driver takes is no error. Then, as a boot
/// manager's connect-all, runs the drivers the connect let dispatch (AAVMF's
/// network stack, once a virtio RNG is up: issue #1085) and connects again,
/// until none are left.
pub fn connectAll(bs: *BootServices) BootServices.LocateHandleBufferError!void {
    const dxe = DxeServices.find();
    while (true) {
        try connectOnce(bs);
        const d = dxe orelse return;
        if (!d.dispatch()) return;
    }
}

fn connectOnce(bs: *BootServices) BootServices.LocateHandleBufferError!void {
    const hs = (try bs.locateHandleBuffer(.all_handles)) orelse return;
    defer bs.freePool(@ptrCast(hs.ptr)) catch {};
    for (hs) |h| bs.connectController(h, null, null, true) catch {};
}

/// An IPv4 interface's address and subnet mask.
pub const Lease = struct { address: Ipv4Address, mask: Ipv4Address };

pub const Error = BootServices.LocateHandleBufferError || BootServices.HandleProtocolError || Ip4Config2.SetDataError || Ip4Config2.GetDataError || Ip6Config.GetDataError || uefi.UnexpectedError || error{ NoInterface, NoAddress };

const InfoBuf = [1024]u8;

/// The IPv4 interface whose NIC has hardware address `mac`.
pub fn interfaceByMac(bs: *BootServices, mac: [6]u8) Error!uefi.Handle {
    const hs = (try bs.locateHandleBuffer(.{ .by_protocol = &Ip4Config2.guid })) orelse return error.NoInterface;
    defer bs.freePool(@ptrCast(hs.ptr)) catch {};
    var buf: InfoBuf align(@alignOf(Ip4Config2.InterfaceInfo)) = undefined;
    for (hs) |h| {
        const i = try (try config(bs, h)).interfaceInfo(&buf);
        if (i.hw_address_size == mac.len and std.mem.eql(u8, i.hw_address.address[0..mac.len], &mac)) return h;
    }
    return error.NoInterface;
}

/// Puts the interface on DHCP and waits up to `timeout_ms` for its
/// address (`NoAddress` if none comes).
pub fn dhcp4(bs: *BootServices, interface: uefi.Handle, timeout_ms: u32) Error!Lease {
    const cfg = try config(bs, interface);
    try cfg.setPolicy(.dhcp);
    return waitAddress(bs, cfg, null, timeout_ms);
}

/// Gives the interface `lease` as a static address and waits up to
/// `timeout_ms` until it is in force.
pub fn static4(bs: *BootServices, interface: uefi.Handle, lease: Lease, timeout_ms: u32) Error!void {
    const cfg = try config(bs, interface);
    try cfg.setPolicy(.static);
    try cfg.setManualAddress(.{ .address = lease.address, .subnet_mask = lease.mask });
    _ = try waitAddress(bs, cfg, lease.address, timeout_ms);
}

/// Waits up to `timeout_ms` for the interface's IPv6 link-local address,
/// which it takes by itself once no other host has it.
pub fn linkLocal6(bs: *BootServices, interface: uefi.Handle, timeout_ms: u32) Error!uefi.Ipv6Address {
    const cfg = (try bs.handleProtocol(Ip6Config, interface)) orelse return error.NoInterface;
    var buf: InfoBuf align(@alignOf(Ip6Config.InterfaceInfo)) = undefined;
    var waited: u32 = 0;
    while (waited <= timeout_ms) : (waited += 10) {
        for ((try cfg.interfaceInfo(&buf)).addresses()) |a| {
            if (a.address[0] == 0xfe and a.address[1] & 0xc0 == 0x80) return .{ .address = a.address };
        }
        try bs.stall(10_000);
    }
    return error.NoAddress;
}

/// Polls the interface until it has an address, `want` if given.
fn waitAddress(bs: *BootServices, cfg: *Ip4Config2, want: ?Ipv4Address, timeout_ms: u32) Error!Lease {
    var buf: InfoBuf align(@alignOf(Ip4Config2.InterfaceInfo)) = undefined;
    var waited: u32 = 0;
    while (waited <= timeout_ms) : (waited += 10) {
        const i = try cfg.interfaceInfo(&buf);
        const a = i.station_address.address;
        const ok = if (want) |w| std.mem.eql(u8, &a, &w.address) else !std.mem.allEqual(u8, &a, 0);
        if (ok) return .{ .address = i.station_address, .mask = i.subnet_mask };
        try bs.stall(10_000);
    }
    return error.NoAddress;
}

fn config(bs: *BootServices, h: uefi.Handle) Error!*Ip4Config2 {
    return (try bs.handleProtocol(Ip4Config2, h)) orelse error.NoInterface;
}
