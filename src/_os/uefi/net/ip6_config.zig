//! `EFI_IP6_CONFIG_PROTOCOL`'s interface information (UEFI 2.10, section
//! 28.4.1). std's `Ip6Config.getData` reads it into a buffer of the struct's
//! size only, which the address list that follows it never fits.

const std = @import("std");

const uefi = std.os.uefi;
const Status = uefi.Status;
const cc = uefi.cc;
const MacAddress = uefi.MacAddress;
const Ip6 = uefi.protocol.Ip6;

pub const Ip6Config = extern struct {
    _set_data: *const fn (*const Ip6Config, DataType, usize, *const anyopaque) callconv(cc) Status,
    _get_data: *const fn (*const Ip6Config, DataType, *usize, ?*anyopaque) callconv(cc) Status,
    _register_data_notify: *const anyopaque,
    _unregister_data_notify: *const anyopaque,

    pub const guid = uefi.protocol.Ip6Config.guid;

    pub const DataType = enum(u32) {
        interface_info,
        alt_interface_id,
        policy,
        dup_addr_detect_transmits,
        manual_address,
        gateway,
        dns_server,
        _,
    };

    /// `EFI_IP6_CONFIG_INTERFACE_INFO`; its address and route lists follow
    /// it in the same buffer.
    pub const InterfaceInfo = extern struct {
        name: [32]u16,
        if_type: u8,
        hw_address_size: u32,
        hw_address: MacAddress,
        address_info_count: u32,
        address_info: [*]Ip6.AddressInfo,
        route_count: u32,
        route_table: ?[*]Ip6.RouteTable,

        pub fn addresses(self: *const InterfaceInfo) []const Ip6.AddressInfo {
            return self.address_info[0..self.address_info_count];
        }
    };

    pub const GetDataError = uefi.UnexpectedError || error{ InvalidParameter, BufferTooSmall, NotReady, NotFound };

    /// The interface's information into `buf`, which also takes its lists
    /// (`BufferTooSmall` if it cannot).
    pub fn interfaceInfo(self: *const Ip6Config, buf: []align(@alignOf(InterfaceInfo)) u8) GetDataError!*const InterfaceInfo {
        var size = buf.len;
        return switch (self._get_data(self, .interface_info, &size, @ptrCast(buf.ptr))) {
            .success => @ptrCast(buf.ptr),
            .invalid_parameter => error.InvalidParameter,
            .buffer_too_small => error.BufferTooSmall,
            .not_ready => error.NotReady,
            .not_found => error.NotFound,
            else => |s| uefi.unexpectedStatus(s),
        };
    }
};
