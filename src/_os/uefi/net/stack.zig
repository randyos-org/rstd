//! The firmware's network stack, brought up: OVMF's and AAVMF's boot
//! manager connects only the boot devices, so a NIC's driver and the IP,
//! UDP and TCP drivers above it bind only when asked (#818).

const std = @import("std");

const uefi = std.os.uefi;

/// Connects every handle's drivers, recursively, as the UEFI shell's
/// `connect -r` does; a handle no driver takes is no error.
pub fn connectAll(bs: *uefi.tables.BootServices) uefi.tables.BootServices.LocateHandleBufferError!void {
    const hs = (try bs.locateHandleBuffer(.all_handles)) orelse return;
    defer bs.freePool(@ptrCast(hs.ptr)) catch {};
    for (hs) |h| bs.connectController(h, null, null, true) catch {};
}
