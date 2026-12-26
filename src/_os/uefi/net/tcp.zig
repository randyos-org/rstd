//! What TCP4 and TCP6 share (UEFI 2.10, sections 28.1 and 28.2): the
//! connection state, options, tokens and status mappings.

const std = @import("std");

const uefi = std.os.uefi;
const Event = uefi.Event;
const Status = uefi.Status;
const Handle = uefi.Handle;

pub const State = enum(u32) {
    closed,
    listen,
    syn_sent,
    syn_received,
    established,
    fin_wait1,
    fin_wait2,
    closing,
    time_wait,
    close_wait,
    last_ack,
    _,
};

/// `EFI_TCP4_OPTION`; zero leaves a field at the driver's default.
pub const Option = extern struct {
    receive_buffer_size: u32 = 0,
    send_buffer_size: u32 = 0,
    max_syn_back_log: u32 = 0,
    connection_timeout: u32 = 0,
    data_retries: u32 = 0,
    fin_timeout: u32 = 0,
    time_wait_timeout: u32 = 0,
    keep_alive_probes: u32 = 0,
    keep_alive_time: u32 = 0,
    keep_alive_interval: u32 = 0,
    enable_nagle: bool = false,
    enable_time_stamp: bool = false,
    enable_window_scaling: bool = false,
    enable_selective_ack: bool = false,
    enable_path_mtu_discovery: bool = false,
};

pub const CompletionToken = extern struct {
    event: Event,
    status: Status = .success,
};

pub const ConnectionToken = extern struct {
    completion: CompletionToken,
};

/// `new_child` is the accepted connection's handle, a child of the
/// service binding that made the listener.
pub const ListenToken = extern struct {
    completion: CompletionToken,
    new_child: ?Handle = null,
};

pub const Fragment = extern struct {
    fragment_length: u32,
    fragment_buffer: [*]u8,
};

/// `EFI_TCP4_RECEIVE_DATA` with one fragment, which the caller supplies
/// and the driver fills; `data_length` is then what it holds.
pub const ReceiveData = extern struct {
    urgent: bool = false,
    data_length: u32,
    fragment_count: u32 = 1,
    fragment: Fragment,

    pub fn init(buf: []u8) ReceiveData {
        return .{ .data_length = @intCast(buf.len), .fragment = .{ .fragment_length = @intCast(buf.len), .fragment_buffer = buf.ptr } };
    }
};

/// `EFI_TCP4_TRANSMIT_DATA` with one fragment.
pub const TransmitData = extern struct {
    push: bool = false,
    urgent: bool = false,
    data_length: u32,
    fragment_count: u32 = 1,
    fragment: Fragment,

    pub fn init(bytes: []u8) TransmitData {
        return .{ .data_length = @intCast(bytes.len), .fragment = .{ .fragment_length = @intCast(bytes.len), .fragment_buffer = bytes.ptr } };
    }
};

pub const IoToken = extern struct {
    completion: CompletionToken,
    packet: extern union {
        rx_data: *ReceiveData,
        tx_data: *TransmitData,
    },
};

pub const CloseToken = extern struct {
    completion: CompletionToken,
    abort_on_close: bool = false,
};

pub const GetModeDataError = uefi.UnexpectedError || error{ NotStarted, InvalidParameter };
pub const ConfigureError = uefi.UnexpectedError || error{ NoMapping, InvalidParameter, AccessDenied, DeviceError, Unsupported, OutOfResources };
/// Connect, accept and close.
pub const RequestError = uefi.UnexpectedError || error{ NotStarted, AccessDenied, InvalidParameter, OutOfResources, DeviceError };
pub const TransmitError = uefi.UnexpectedError || error{ NotStarted, NoMapping, InvalidParameter, AccessDenied, NotReady, OutOfResources, NetworkUnreachable };
pub const ReceiveError = uefi.UnexpectedError || error{ NotStarted, NoMapping, InvalidParameter, OutOfResources, DeviceError, AccessDenied, ConnectionFin, NotReady };
pub const CancelError = uefi.UnexpectedError || error{ InvalidParameter, NotStarted, NotFound, Unsupported };
pub const PollError = uefi.UnexpectedError || error{ InvalidParameter, DeviceError, Timeout };

pub fn modeError(s: Status) GetModeDataError!void {
    return switch (s) {
        .success => {},
        .not_started => error.NotStarted,
        .invalid_parameter => error.InvalidParameter,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn configureError(s: Status) ConfigureError!void {
    return switch (s) {
        .success => {},
        .no_mapping => error.NoMapping,
        .invalid_parameter => error.InvalidParameter,
        .access_denied => error.AccessDenied,
        .device_error => error.DeviceError,
        .unsupported => error.Unsupported,
        .out_of_resources => error.OutOfResources,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn requestError(s: Status) RequestError!void {
    return switch (s) {
        .success => {},
        .not_started => error.NotStarted,
        .access_denied => error.AccessDenied,
        .invalid_parameter => error.InvalidParameter,
        .out_of_resources => error.OutOfResources,
        .device_error => error.DeviceError,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn transmitError(s: Status) TransmitError!void {
    return switch (s) {
        .success => {},
        .not_started => error.NotStarted,
        .no_mapping => error.NoMapping,
        .invalid_parameter => error.InvalidParameter,
        .access_denied => error.AccessDenied,
        .not_ready => error.NotReady,
        .out_of_resources => error.OutOfResources,
        .network_unreachable => error.NetworkUnreachable,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn receiveError(s: Status) ReceiveError!void {
    return switch (s) {
        .success => {},
        .not_started => error.NotStarted,
        .no_mapping => error.NoMapping,
        .invalid_parameter => error.InvalidParameter,
        .out_of_resources => error.OutOfResources,
        .device_error => error.DeviceError,
        .access_denied => error.AccessDenied,
        .connection_fin => error.ConnectionFin,
        .not_ready => error.NotReady,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn cancelError(s: Status) CancelError!void {
    return switch (s) {
        .success => {},
        .invalid_parameter => error.InvalidParameter,
        .not_started => error.NotStarted,
        .not_found => error.NotFound,
        .unsupported => error.Unsupported,
        else => uefi.unexpectedStatus(s),
    };
}

/// `EFI_NOT_READY`, nothing to move, is no error.
pub fn pollError(s: Status) PollError!void {
    return switch (s) {
        .success, .not_ready => {},
        .invalid_parameter => error.InvalidParameter,
        .device_error => error.DeviceError,
        .timeout => error.Timeout,
        else => uefi.unexpectedStatus(s),
    };
}
