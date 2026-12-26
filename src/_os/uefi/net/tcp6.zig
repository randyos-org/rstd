//! `EFI_TCP6_PROTOCOL` (UEFI 2.10, section 28.2), which std lacks; the
//! tokens it shares with TCP4 are in `tcp.zig`. A child of the TCP6
//! service binding (`service_bindings.Tcp6`).

const std = @import("std");
const tcp = @import("tcp.zig");

const uefi = std.os.uefi;
const Guid = uefi.Guid;
const Status = uefi.Status;
const Ipv6Address = uefi.Ipv6Address;
const cc = uefi.cc;

pub const Tcp6 = extern struct {
    _get_mode_data: *const fn (*const Tcp6, ?*tcp.State, ?*Config, ?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(cc) Status,
    _configure: *const fn (*const Tcp6, ?*const Config) callconv(cc) Status,
    _connect: *const fn (*const Tcp6, *tcp.ConnectionToken) callconv(cc) Status,
    _accept: *const fn (*const Tcp6, *tcp.ListenToken) callconv(cc) Status,
    _transmit: *const fn (*const Tcp6, *tcp.IoToken) callconv(cc) Status,
    _receive: *const fn (*const Tcp6, *tcp.IoToken) callconv(cc) Status,
    _close: *const fn (*const Tcp6, *tcp.CloseToken) callconv(cc) Status,
    _cancel: *const fn (*const Tcp6, ?*tcp.CompletionToken) callconv(cc) Status,
    _poll: *const fn (*const Tcp6) callconv(cc) Status,

    pub const guid align(8) = Guid{
        .time_low = 0x46e44855,
        .time_mid = 0xbd60,
        .time_high_and_version = 0x4ab7,
        .clock_seq_high_and_reserved = 0xab,
        .clock_seq_low = 0x0d,
        .node = [_]u8{ 0xa6, 0x79, 0xb9, 0x44, 0x7d, 0x77 },
    };

    pub const GetModeDataError = tcp.GetModeDataError;
    pub const ConfigureError = tcp.ConfigureError;
    pub const RequestError = tcp.RequestError;
    pub const TransmitError = tcp.TransmitError;
    pub const ReceiveError = tcp.ReceiveError;
    pub const CancelError = tcp.CancelError;
    pub const PollError = tcp.PollError;

    /// The connection's state.
    pub fn state(self: *const Tcp6) GetModeDataError!tcp.State {
        var s: tcp.State = undefined;
        try tcp.modeError(self._get_mode_data(self, &s, null, null, null, null));
        return s;
    }

    /// The instance's configuration, without its options (the driver
    /// fills in `options` only where it points).
    pub fn getConfig(self: *const Tcp6) GetModeDataError!Config {
        var c: Config = .{};
        try tcp.modeError(self._get_mode_data(self, null, &c, null, null, null));
        return c;
    }

    /// Configures the instance, or with null resets it, aborting its
    /// connection.
    pub fn configure(self: *const Tcp6, config: ?*const Config) ConfigureError!void {
        return tcp.configureError(self._configure(self, config));
    }

    /// Starts an active open; the token's event signals once it is done.
    pub fn connect(self: *const Tcp6, token: *tcp.ConnectionToken) RequestError!void {
        return tcp.requestError(self._connect(self, token));
    }

    /// Queues `token` for a connection to a passive instance; its event
    /// signals with `new_child` set.
    pub fn accept(self: *const Tcp6, token: *tcp.ListenToken) RequestError!void {
        return tcp.requestError(self._accept(self, token));
    }

    /// Queues `token`'s `tx_data`.
    pub fn transmit(self: *const Tcp6, token: *tcp.IoToken) TransmitError!void {
        return tcp.transmitError(self._transmit(self, token));
    }

    /// Queues `token`'s `rx_data` to be filled.
    pub fn receive(self: *const Tcp6, token: *tcp.IoToken) ReceiveError!void {
        return tcp.receiveError(self._receive(self, token));
    }

    /// Starts a graceful close, or a reset with `abort_on_close`.
    pub fn close(self: *const Tcp6, token: *tcp.CloseToken) RequestError!void {
        return tcp.requestError(self._close(self, token));
    }

    /// Cancels `token`, or with null every queued one.
    pub fn cancel(self: *const Tcp6, token: ?*tcp.CompletionToken) CancelError!void {
        return tcp.cancelError(self._cancel(self, token));
    }

    /// Moves packets between the NIC and the queues.
    pub fn poll(self: *const Tcp6) PollError!void {
        return tcp.pollError(self._poll(self));
    }

    /// `EFI_TCP6_ACCESS_POINT`: an active one connects to the remote end,
    /// a passive one listens on `station_port`. An unspecified station
    /// address lets the driver pick one.
    pub const AccessPoint = extern struct {
        station_address: Ipv6Address = .{ .address = @splat(0) },
        station_port: u16 = 0,
        remote_address: Ipv6Address = .{ .address = @splat(0) },
        remote_port: u16 = 0,
        active: bool = true,
    };

    /// `EFI_TCP6_CONFIG_DATA`; no options leaves the driver's defaults.
    pub const Config = extern struct {
        traffic_class: u8 = 0,
        hop_limit: u8 = 64,
        access_point: AccessPoint = .{},
        options: ?*tcp.Option = null,
    };
};
