//! `EFI_IP6_CONFIG_PROTOCOL`'s interface information and DNS servers (UEFI
//! 2.10, section 28.4.1). std's `Ip6Config.getData` reads the information
//! into a buffer of the struct's size only, which the address list that
//! follows it never fits.

const std = @import("std");

const uefi = std.os.uefi;
const Status = uefi.Status;
const cc = uefi.cc;
const MacAddress = uefi.MacAddress;
const Ipv6Address = uefi.Ipv6Address;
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
        try getError(self._get_data(self, .interface_info, &size, @ptrCast(buf.ptr)));
        return @ptrCast(buf.ptr);
    }

    /// The interface's DNS servers into `buf`; none is no error
    /// (`BufferTooSmall` if they do not fit).
    pub fn dnsServers(self: *const Ip6Config, buf: []Ipv6Address) GetDataError![]Ipv6Address {
        var size = buf.len * @sizeOf(Ipv6Address);
        getError(self._get_data(self, .dns_server, &size, @ptrCast(buf.ptr))) catch |e| return switch (e) {
            error.NotFound => buf[0..0],
            else => e,
        };
        return buf[0 .. size / @sizeOf(Ipv6Address)];
    }

    pub const SetDataError = uefi.UnexpectedError || error{ InvalidParameter, WriteProtected, AccessDenied, BadBufferSize, Unsupported, OutOfResources, DeviceError };

    /// Sets the DNS servers. The firmware may check their reach first,
    /// applying them later (`EFI_NOT_READY`, no error).
    pub fn setDnsServers(self: *const Ip6Config, servers: []const Ipv6Address) SetDataError!void {
        return switch (self._set_data(self, .dns_server, servers.len * @sizeOf(Ipv6Address), @ptrCast(servers.ptr))) {
            .success, .not_ready => {},
            .invalid_parameter => error.InvalidParameter,
            .write_protected => error.WriteProtected,
            .access_denied => error.AccessDenied,
            .bad_buffer_size => error.BadBufferSize,
            .unsupported => error.Unsupported,
            .out_of_resources => error.OutOfResources,
            .device_error => error.DeviceError,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    fn getError(s: Status) GetDataError!void {
        return switch (s) {
            .success => {},
            .invalid_parameter => error.InvalidParameter,
            .buffer_too_small => error.BufferTooSmall,
            .not_ready => error.NotReady,
            .not_found => error.NotFound,
            else => uefi.unexpectedStatus(s),
        };
    }
};
