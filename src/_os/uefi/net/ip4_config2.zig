//! `EFI_IP4_CONFIG2_PROTOCOL` (UEFI 2.10, chapter 28), which std lacks:
//! an interface's IPv4 policy (static or DHCP) and what it got.

const std = @import("std");

const uefi = std.os.uefi;
const Guid = uefi.Guid;
const Event = uefi.Event;
const Status = uefi.Status;
const cc = uefi.cc;
const MacAddress = uefi.MacAddress;
const Ipv4Address = uefi.Ipv4Address;

pub const Ip4Config2 = extern struct {
    _set_data: *const fn (*const Ip4Config2, DataType, usize, *const anyopaque) callconv(cc) Status,
    _get_data: *const fn (*const Ip4Config2, DataType, *usize, ?*anyopaque) callconv(cc) Status,
    _register_data_notify: *const fn (*const Ip4Config2, DataType, Event) callconv(cc) Status,
    _unregister_data_notify: *const fn (*const Ip4Config2, DataType, Event) callconv(cc) Status,

    pub const guid align(8) = Guid{
        .time_low = 0x5b446ed1,
        .time_mid = 0xe30b,
        .time_high_and_version = 0x4faa,
        .clock_seq_high_and_reserved = 0x87,
        .clock_seq_low = 0x1a,
        .node = [_]u8{ 0x36, 0x54, 0xec, 0xa3, 0x60, 0x80 },
    };

    pub const DataType = enum(u32) {
        interface_info,
        policy,
        manual_address,
        gateway,
        dns_server,
        _,
    };

    pub const Policy = enum(u32) { static, dhcp, _ };

    /// `EFI_IP4_CONFIG2_INTERFACE_INFO`, its route table after it in the
    /// same buffer.
    pub const InterfaceInfo = extern struct {
        name: [32]u16,
        if_type: u8,
        hw_address_size: u32,
        hw_address: MacAddress,
        station_address: Ipv4Address,
        subnet_mask: Ipv4Address,
        route_table_size: u32,
        route_table: ?*anyopaque,
    };

    pub const SetDataError = uefi.UnexpectedError || error{ InvalidParameter, WriteProtected, AccessDenied, NotReady, BadBufferSize, Unsupported, OutOfResources, DeviceError };
    pub const GetDataError = uefi.UnexpectedError || error{ InvalidParameter, BufferTooSmall, NotReady, NotFound };

    /// Sets the policy. Asking for the policy in force is no error
    /// (`EFI_ABORTED`, which edk2 returns for a static one).
    pub fn setPolicy(self: *const Ip4Config2, policy: Policy) SetDataError!void {
        switch (self._set_data(self, .policy, @sizeOf(Policy), @ptrCast(&policy))) {
            .success, .aborted => {},
            else => |s| return setError(s),
        }
    }

    /// `EFI_IP4_CONFIG2_MANUAL_ADDRESS`.
    pub const ManualAddress = extern struct {
        address: Ipv4Address,
        subnet_mask: Ipv4Address,
    };

    /// Sets a static policy's address. The firmware may first check that no
    /// other host has it, applying it later (`EFI_NOT_READY`, no error).
    pub fn setManualAddress(self: *const Ip4Config2, address: ManualAddress) SetDataError!void {
        switch (self._set_data(self, .manual_address, @sizeOf(ManualAddress), @ptrCast(&address))) {
            .success, .not_ready => {},
            else => |s| return setError(s),
        }
    }

    pub fn getPolicy(self: *const Ip4Config2) GetDataError!Policy {
        var p: Policy = undefined;
        var size: usize = @sizeOf(Policy);
        try getError(self._get_data(self, .policy, &size, @ptrCast(&p)));
        return p;
    }

    /// The interface's information into `buf`, which also takes its route
    /// table (`BufferTooSmall` if it cannot).
    pub fn interfaceInfo(self: *const Ip4Config2, buf: []align(@alignOf(InterfaceInfo)) u8) GetDataError!*const InterfaceInfo {
        var size = buf.len;
        try getError(self._get_data(self, .interface_info, &size, @ptrCast(buf.ptr)));
        return @ptrCast(buf.ptr);
    }

    /// The interface's DNS servers, from DHCP or set, into `buf`; none is
    /// no error (`BufferTooSmall` if they do not fit).
    pub fn dnsServers(self: *const Ip4Config2, buf: []Ipv4Address) GetDataError![]Ipv4Address {
        var size = buf.len * @sizeOf(Ipv4Address);
        getError(self._get_data(self, .dns_server, &size, @ptrCast(buf.ptr))) catch |e| return switch (e) {
            error.NotFound => buf[0..0],
            else => e,
        };
        return buf[0 .. size / @sizeOf(Ipv4Address)];
    }

    /// Sets a static policy's DNS servers.
    pub fn setDnsServers(self: *const Ip4Config2, servers: []const Ipv4Address) SetDataError!void {
        switch (self._set_data(self, .dns_server, servers.len * @sizeOf(Ipv4Address), @ptrCast(servers.ptr))) {
            .success, .not_ready => {},
            else => |s| return setError(s),
        }
    }

    fn setError(s: Status) SetDataError {
        return switch (s) {
            .invalid_parameter => error.InvalidParameter,
            .write_protected => error.WriteProtected,
            .access_denied => error.AccessDenied,
            .not_ready => error.NotReady,
            .bad_buffer_size => error.BadBufferSize,
            .unsupported => error.Unsupported,
            .out_of_resources => error.OutOfResources,
            .device_error => error.DeviceError,
            else => uefi.unexpectedStatus(s),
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
