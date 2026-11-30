//! The PI specification's DXE Services Table (PI 1.8, volume 2, 7.2), for its
//! `Dispatch`: drivers whose dependencies a connect satisfied only now (the
//! network stack's on an `EFI_RNG_PROTOCOL` from a device, issue #1085) run
//! only when the dispatcher is called again, as a boot manager's connect-all
//! does.

const std = @import("std");

const uefi = std.os.uefi;
const Guid = uefi.Guid;
const Status = uefi.Status;

pub const DxeServices = extern struct {
    hdr: uefi.tables.TableHeader,
    /// `AddMemorySpace` to `GetIoSpaceMap`, which rstd does not call.
    _space: [13]*const anyopaque,
    _dispatch: *const fn () callconv(uefi.cc) Status,

    /// `gEfiDxeServicesTableGuid`.
    pub const guid: Guid = .{
        .time_low = 0x05ad34ba,
        .time_mid = 0x6f02,
        .time_high_and_version = 0x4214,
        .clock_seq_high_and_reserved = 0x95,
        .clock_seq_low = 0x2e,
        .node = [_]u8{ 0x4d, 0xa0, 0x39, 0x8e, 0x2b, 0xb9 },
    };

    /// The firmware's table, from the system table's configuration tables;
    /// null where it has none (a firmware not built on PI).
    pub fn find() ?*const DxeServices {
        const st = uefi.system_table;
        for (st.configuration_table[0..st.number_of_table_entries]) |t| {
            if (t.vendor_guid.eql(guid)) return @ptrCast(@alignCast(t.vendor_table));
        }
        return null;
    }

    /// Runs the drivers whose dependencies are now met; false when none were.
    pub fn dispatch(self: *const DxeServices) bool {
        return self._dispatch() == .success;
    }
};
