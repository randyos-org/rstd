//! `EFI_UDP4_PROTOCOL` (UEFI 2.10, chapter 30), which std lacks; after
//! std's `Udp6` (`lib/std/os/uefi/protocol/udp6.zig`). A child of the
//! UDP4 service binding (`service_bindings.Udp4`).

const std = @import("std");

const uefi = std.os.uefi;
const Guid = uefi.Guid;
const Event = uefi.Event;
const Status = uefi.Status;
const Time = uefi.Time;
const Ipv4Address = uefi.Ipv4Address;
const cc = uefi.cc;

pub const Udp4 = extern struct {
    _get_mode_data: *const fn (*const Udp4, ?*Config, ?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(cc) Status,
    _configure: *const fn (*const Udp4, ?*const Config) callconv(cc) Status,
    _groups: *const fn (*const Udp4, bool, ?*const Ipv4Address) callconv(cc) Status,
    _routes: *const fn (*const Udp4, bool, *const Ipv4Address, *const Ipv4Address, *const Ipv4Address) callconv(cc) Status,
    _transmit: *const fn (*const Udp4, *CompletionToken) callconv(cc) Status,
    _receive: *const fn (*const Udp4, *CompletionToken) callconv(cc) Status,
    _cancel: *const fn (*const Udp4, ?*CompletionToken) callconv(cc) Status,
    _poll: *const fn (*const Udp4) callconv(cc) Status,

    pub const guid align(8) = Guid{
        .time_low = 0x3ad9df29,
        .time_mid = 0x4501,
        .time_high_and_version = 0x478d,
        .clock_seq_high_and_reserved = 0xb1,
        .clock_seq_low = 0xf8,
        .node = [_]u8{ 0x7f, 0x7f, 0xe7, 0x0e, 0x50, 0xf3 },
    };

    pub const GetModeDataError = uefi.UnexpectedError || error{ NotStarted, InvalidParameter };
    pub const ConfigureError = uefi.UnexpectedError || error{ NoMapping, InvalidParameter, AlreadyStarted, AccessDenied, OutOfResources, DeviceError };
    pub const GroupsError = uefi.UnexpectedError || error{ NotStarted, NoMapping, OutOfResources, InvalidParameter, AlreadyStarted, NotFound, DeviceError };
    pub const RoutesError = uefi.UnexpectedError || error{ NotStarted, NoMapping, InvalidParameter, OutOfResources, NotFound, AccessDenied };
    pub const TransmitError = uefi.UnexpectedError || error{ NotStarted, NoMapping, InvalidParameter, AccessDenied, NotReady, OutOfResources, NotFound, BadBufferSize };
    pub const ReceiveError = uefi.UnexpectedError || error{ NotStarted, NoMapping, InvalidParameter, OutOfResources, DeviceError, AccessDenied, NotReady, IcmpError };
    pub const CancelError = uefi.UnexpectedError || error{ InvalidParameter, NotStarted, NoMapping, NotFound };
    pub const PollError = uefi.UnexpectedError || error{ InvalidParameter, DeviceError, Timeout };

    /// The instance's configuration (`GetModeData`'s first part; the IP4,
    /// MNP and SNP mode data are not asked for).
    pub fn getConfig(self: *const Udp4) GetModeDataError!Config {
        var c: Config = undefined;
        return switch (self._get_mode_data(self, &c, null, null, null)) {
            .success => c,
            .not_started => error.NotStarted,
            .invalid_parameter => error.InvalidParameter,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Configures the instance, or with null resets it.
    pub fn configure(self: *const Udp4, config: ?*const Config) ConfigureError!void {
        return switch (self._configure(self, config)) {
            .success => {},
            .no_mapping => error.NoMapping,
            .invalid_parameter => error.InvalidParameter,
            .already_started => error.AlreadyStarted,
            .access_denied => error.AccessDenied,
            .out_of_resources => error.OutOfResources,
            .device_error => error.DeviceError,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Joins (`join`) or leaves a multicast group; leaving with null leaves
    /// every group.
    pub fn groups(self: *const Udp4, join: bool, address: ?*const Ipv4Address) GroupsError!void {
        return switch (self._groups(self, join, address)) {
            .success => {},
            .not_started => error.NotStarted,
            .no_mapping => error.NoMapping,
            .out_of_resources => error.OutOfResources,
            .invalid_parameter => error.InvalidParameter,
            .already_started => error.AlreadyStarted,
            .not_found => error.NotFound,
            .device_error => error.DeviceError,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Adds a route, or with `delete` removes it.
    pub fn routes(self: *const Udp4, delete: bool, subnet: *const Ipv4Address, mask: *const Ipv4Address, gateway: *const Ipv4Address) RoutesError!void {
        return switch (self._routes(self, delete, subnet, mask, gateway)) {
            .success => {},
            .not_started => error.NotStarted,
            .no_mapping => error.NoMapping,
            .invalid_parameter => error.InvalidParameter,
            .out_of_resources => error.OutOfResources,
            .not_found => error.NotFound,
            .access_denied => error.AccessDenied,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Queues `token`'s `tx_data`; its event signals when it is sent.
    pub fn transmit(self: *const Udp4, token: *CompletionToken) TransmitError!void {
        return switch (self._transmit(self, token)) {
            .success => {},
            .not_started => error.NotStarted,
            .no_mapping => error.NoMapping,
            .invalid_parameter => error.InvalidParameter,
            .access_denied => error.AccessDenied,
            .not_ready => error.NotReady,
            .out_of_resources => error.OutOfResources,
            .not_found => error.NotFound,
            .bad_buffer_size => error.BadBufferSize,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Queues `token` for a datagram; its event signals with `rx_data` set,
    /// which goes back through its `recycle_signal`.
    pub fn receive(self: *const Udp4, token: *CompletionToken) ReceiveError!void {
        return switch (self._receive(self, token)) {
            .success => {},
            .not_started => error.NotStarted,
            .no_mapping => error.NoMapping,
            .invalid_parameter => error.InvalidParameter,
            .out_of_resources => error.OutOfResources,
            .device_error => error.DeviceError,
            .access_denied => error.AccessDenied,
            .not_ready => error.NotReady,
            .icmp_error => error.IcmpError,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Cancels `token`, or with null every queued one.
    pub fn cancel(self: *const Udp4, token: ?*CompletionToken) CancelError!void {
        return switch (self._cancel(self, token)) {
            .success => {},
            .invalid_parameter => error.InvalidParameter,
            .not_started => error.NotStarted,
            .no_mapping => error.NoMapping,
            .not_found => error.NotFound,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Moves packets between the NIC and the queues.
    pub fn poll(self: *const Udp4) PollError!void {
        return switch (self._poll(self)) {
            .success, .not_ready => {},
            .invalid_parameter => error.InvalidParameter,
            .device_error => error.DeviceError,
            .timeout => error.Timeout,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// `EFI_UDP4_CONFIG_DATA`.
    pub const Config = extern struct {
        accept_broadcast: bool = false,
        accept_promiscuous: bool = false,
        accept_any_port: bool = false,
        allow_duplicate_port: bool = false,
        type_of_service: u8 = 0,
        time_to_live: u8 = 64,
        do_not_fragment: bool = false,
        receive_timeout: u32 = 0,
        transmit_timeout: u32 = 0,
        use_default_address: bool = true,
        station_address: Ipv4Address = .{ .address = @splat(0) },
        subnet_mask: Ipv4Address = .{ .address = @splat(0) },
        station_port: u16 = 0,
        remote_address: Ipv4Address = .{ .address = @splat(0) },
        remote_port: u16 = 0,
    };

    /// `EFI_UDP4_COMPLETION_TOKEN`.
    pub const CompletionToken = extern struct {
        event: Event,
        status: Status = .success,
        packet: extern union {
            rx_data: ?*ReceiveData,
            tx_data: *TransmitData,
        },
    };

    /// `EFI_UDP4_SESSION_DATA`.
    pub const SessionData = extern struct {
        source_address: Ipv4Address,
        source_port: u16,
        destination_address: Ipv4Address,
        destination_port: u16,
    };

    /// `EFI_UDP4_FRAGMENT_DATA`.
    pub const Fragment = extern struct {
        fragment_length: u32,
        fragment_buffer: [*]u8,
    };

    /// `EFI_UDP4_RECEIVE_DATA`, its fragment table after it.
    pub const ReceiveData = extern struct {
        timestamp: Time,
        recycle_signal: Event,
        session: SessionData,
        data_length: u32,
        fragment_count: u32,

        pub fn fragments(self: *ReceiveData) []Fragment {
            return @as([*]Fragment, @ptrCast(@alignCast(@as([*]u8, @ptrCast(self)) + @sizeOf(ReceiveData))))[0..self.fragment_count];
        }
    };

    /// `EFI_UDP4_TRANSMIT_DATA` with one fragment, as most sends take.
    pub const TransmitData = extern struct {
        session: ?*SessionData = null,
        gateway: ?*Ipv4Address = null,
        data_length: u32,
        fragment_count: u32 = 1,
        fragment: Fragment,
    };
};
