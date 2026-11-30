//! The firmware's network stack, brought up: OVMF's and AAVMF's boot
//! manager connects only the boot devices, so a NIC's driver and the IP,
//! UDP and TCP drivers above it bind only when asked (#818).

const std = @import("std");
const ip4_config2 = @import("ip4_config2.zig");

const uefi = std.os.uefi;
const BootServices = uefi.tables.BootServices;
const Ipv4Address = uefi.Ipv4Address;
const Ip4Config2 = ip4_config2.Ip4Config2;

/// Connects every handle's drivers, recursively, as the UEFI shell's
/// `connect -r` does; a handle no driver takes is no error.
pub fn connectAll(bs: *BootServices) BootServices.LocateHandleBufferError!void {
    const hs = (try bs.locateHandleBuffer(.all_handles)) orelse return;
    defer bs.freePool(@ptrCast(hs.ptr)) catch {};
    for (hs) |h| bs.connectController(h, null, null, true) catch {};
}

/// An IPv4 interface's address and subnet mask.
pub const Lease = struct { address: Ipv4Address, mask: Ipv4Address };

pub const Dhcp4Error = BootServices.LocateHandleBufferError || BootServices.HandleProtocolError || Ip4Config2.SetDataError || Ip4Config2.GetDataError || uefi.UnexpectedError || error{ NoInterface, NoAddress };

/// Puts the first IPv4 interface on DHCP and waits up to `timeout_ms` for
/// its address (`NoAddress` if none comes).
pub fn dhcp4(bs: *BootServices, timeout_ms: u32) Dhcp4Error!Lease {
    const hs = (try bs.locateHandleBuffer(.{ .by_protocol = &Ip4Config2.guid })) orelse return error.NoInterface;
    defer bs.freePool(@ptrCast(hs.ptr)) catch {};
    const cfg = (try bs.handleProtocol(Ip4Config2, hs[0])) orelse return error.NoInterface;
    try cfg.setPolicy(.dhcp);
    var buf: [1024]u8 align(@alignOf(Ip4Config2.InterfaceInfo)) = undefined;
    var waited: u32 = 0;
    while (waited <= timeout_ms) : (waited += 100) {
        const i = try cfg.interfaceInfo(&buf);
        if (!std.mem.allEqual(u8, &i.station_address.address, 0))
            return .{ .address = i.station_address, .mask = i.subnet_mask };
        try bs.stall(100_000);
    }
    return error.NoAddress;
}
