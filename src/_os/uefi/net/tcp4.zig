//! `EFI_TCP4_PROTOCOL` (UEFI 2.10, section 28.1), which std lacks; what it
//! shares with TCP6 is in `tcp.zig`. A child of the TCP4 service binding
//! (`service_bindings.Tcp4`).

const std = @import("std");
const tcp = @import("tcp.zig");

const uefi = std.os.uefi;
const Guid = uefi.Guid;
const Status = uefi.Status;
const Ipv4Address = uefi.Ipv4Address;
const cc = uefi.cc;

pub const Tcp4 = extern struct {
    _get_mode_data: *const fn (*const Tcp4, ?*tcp.State, ?*Config, ?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(cc) Status,
    _configure: *const fn (*const Tcp4, ?*const Config) callconv(cc) Status,
    _routes: *const fn (*const Tcp4, bool, *const Ipv4Address, *const Ipv4Address, *const Ipv4Address) callconv(cc) Status,
    _connect: *const fn (*const Tcp4, *tcp.ConnectionToken) callconv(cc) Status,
    _accept: *const fn (*const Tcp4, *tcp.ListenToken) callconv(cc) Status,
    _transmit: *const fn (*const Tcp4, *tcp.IoToken) callconv(cc) Status,
    _receive: *const fn (*const Tcp4, *tcp.IoToken) callconv(cc) Status,
    _close: *const fn (*const Tcp4, *tcp.CloseToken) callconv(cc) Status,
    _cancel: *const fn (*const Tcp4, ?*tcp.CompletionToken) callconv(cc) Status,
    _poll: *const fn (*const Tcp4) callconv(cc) Status,

    pub const guid align(8) = Guid{
        .time_low = 0x65530bc7,
        .time_mid = 0xa359,
        .time_high_and_version = 0x410f,
        .clock_seq_high_and_reserved = 0xb0,
        .clock_seq_low = 0x10,
        .node = [_]u8{ 0x5a, 0xad, 0xc7, 0xec, 0x2b, 0x62 },
    };

    pub const GetModeDataError = tcp.GetModeDataError;
    pub const ConfigureError = tcp.ConfigureError;
    pub const RoutesError = uefi.UnexpectedError || error{ NotStarted, NoMapping, InvalidParameter, OutOfResources, NotFound, AccessDenied, Unsupported };
    pub const RequestError = tcp.RequestError;
    pub const TransmitError = tcp.TransmitError;
    pub const ReceiveError = tcp.ReceiveError;
    pub const CancelError = tcp.CancelError;
    pub const PollError = tcp.PollError;

    /// The connection's state.
    pub fn state(self: *const Tcp4) GetModeDataError!tcp.State {
        var s: tcp.State = undefined;
        try tcp.modeError(self._get_mode_data(self, &s, null, null, null, null));
        return s;
    }

    /// The instance's configuration, without its options (the driver
    /// fills in `options` only where it points).
    pub fn getConfig(self: *const Tcp4) GetModeDataError!Config {
        var c: Config = .{};
        try tcp.modeError(self._get_mode_data(self, null, &c, null, null, null));
        return c;
    }

    /// Configures the instance, or with null resets it, aborting its
    /// connection.
    pub fn configure(self: *const Tcp4, config: ?*const Config) ConfigureError!void {
        return tcp.configureError(self._configure(self, config));
    }

    /// Adds a route, or with `delete` removes it.
    pub fn routes(self: *const Tcp4, delete: bool, subnet: *const Ipv4Address, mask: *const Ipv4Address, gateway: *const Ipv4Address) RoutesError!void {
        return switch (self._routes(self, delete, subnet, mask, gateway)) {
            .success => {},
            .not_started => error.NotStarted,
            .no_mapping => error.NoMapping,
            .invalid_parameter => error.InvalidParameter,
            .out_of_resources => error.OutOfResources,
            .not_found => error.NotFound,
            .access_denied => error.AccessDenied,
            .unsupported => error.Unsupported,
            else => |s| uefi.unexpectedStatus(s),
        };
    }

    /// Starts an active open; the token's event signals once it is done.
    pub fn connect(self: *const Tcp4, token: *tcp.ConnectionToken) RequestError!void {
        return tcp.requestError(self._connect(self, token));
    }

    /// Queues `token` for a connection to a passive instance; its event
    /// signals with `new_child` set.
    pub fn accept(self: *const Tcp4, token: *tcp.ListenToken) RequestError!void {
        return tcp.requestError(self._accept(self, token));
    }

    /// Queues `token`'s `tx_data`.
    pub fn transmit(self: *const Tcp4, token: *tcp.IoToken) TransmitError!void {
        return tcp.transmitError(self._transmit(self, token));
    }

    /// Queues `token`'s `rx_data` to be filled.
    pub fn receive(self: *const Tcp4, token: *tcp.IoToken) ReceiveError!void {
        return tcp.receiveError(self._receive(self, token));
    }

    /// Starts a graceful close, or a reset with `abort_on_close`.
    pub fn close(self: *const Tcp4, token: *tcp.CloseToken) RequestError!void {
        return tcp.requestError(self._close(self, token));
    }

    /// Cancels `token`, or with null every queued one.
    pub fn cancel(self: *const Tcp4, token: ?*tcp.CompletionToken) CancelError!void {
        return tcp.cancelError(self._cancel(self, token));
    }

    /// Moves packets between the NIC and the queues.
    pub fn poll(self: *const Tcp4) PollError!void {
        return tcp.pollError(self._poll(self));
    }

    /// `EFI_TCP4_ACCESS_POINT`: an active one connects to the remote end,
    /// a passive one listens on `station_port`.
    pub const AccessPoint = extern struct {
        use_default_address: bool = true,
        station_address: Ipv4Address = .{ .address = @splat(0) },
        subnet_mask: Ipv4Address = .{ .address = @splat(0) },
        station_port: u16 = 0,
        remote_address: Ipv4Address = .{ .address = @splat(0) },
        remote_port: u16 = 0,
        active: bool = true,
    };

    /// `EFI_TCP4_CONFIG_DATA`; no options leaves the driver's defaults.
    pub const Config = extern struct {
        type_of_service: u8 = 0,
        time_to_live: u8 = 64,
        access_point: AccessPoint = .{},
        options: ?*tcp.Option = null,
    };
};
