//! What DNS4 and DNS6 share (UEFI 2.10, section 29.4): the protocol, its
//! completion token and the answers that points at, the same in both but
//! for the address and configuration types.

const std = @import("std");

const uefi = std.os.uefi;
const Event = uefi.Event;
const Status = uefi.Status;

/// `DNS_HOST_TO_ADDR_DATA`; the driver allocates it and its list, which the
/// caller frees (`freeHostToAddr`).
pub fn HostToAddrData(comptime A: type) type {
    return extern struct {
        ip_count: u32,
        ip_list: [*]A,
    };
}

/// `DNS_ADDR_TO_HOST_DATA`, allocated as `HostToAddrData` is.
pub const AddrToHostData = extern struct {
    host_name: [*:0]u16,
};

/// `DNS_RESOURCE_RECORD`.
pub const ResourceRecord = extern struct {
    qname: [*:0]u8,
    qtype: u16,
    qclass: u16,
    ttl: u32,
    data_length: u16,
    rdata: [*]u8,
};

/// `DNS_GENERAL_LOOKUP_DATA`.
pub const GeneralLookupData = extern struct {
    rr_count: usize,
    rr_list: [*]ResourceRecord,
};

/// `EFI_DNS4_COMPLETION_TOKEN`; zero retries leave the instance's.
pub fn CompletionToken(comptime A: type) type {
    return extern struct {
        event: Event,
        status: Status = .success,
        retry_count: u32 = 0,
        retry_interval: u32 = 0,
        rsp_data: extern union {
            h2a: ?*HostToAddrData(A),
            a2h: ?*AddrToHostData,
            glookup: ?*GeneralLookupData,
        } = .{ .h2a = null },
    };
}

/// `EFI_DNS4_CACHE_ENTRY`.
pub fn CacheEntry(comptime A: type) type {
    return extern struct {
        host_name: [*:0]u16,
        ip_address: *A,
        timeout: u32,
    };
}

/// Frees a host-to-address answer and its list.
pub fn freeHostToAddr(bs: *uefi.tables.BootServices, data: anytype) void {
    bs.freePool(@ptrCast(@alignCast(data.ip_list))) catch {};
    bs.freePool(@ptrCast(@alignCast(data))) catch {};
}

pub const ConfigureError = uefi.UnexpectedError || error{ Unsupported, InvalidParameter, OutOfResources, NoMapping, DeviceError, AlreadyStarted, AccessDenied };
/// The lookups: host name to address, address to host name, general.
pub const LookupError = uefi.UnexpectedError || error{ NotStarted, InvalidParameter, NoMapping, OutOfResources, Unsupported, AlreadyStarted };
pub const UpdateDnsCacheError = uefi.UnexpectedError || error{ InvalidParameter, OutOfResources, AccessDenied };
pub const PollError = uefi.UnexpectedError || error{ InvalidParameter, NotStarted, DeviceError, Timeout };
pub const CancelError = uefi.UnexpectedError || error{ InvalidParameter, NotStarted, NotFound };

pub fn configureError(s: Status) ConfigureError!void {
    return switch (s) {
        .success => {},
        .unsupported => error.Unsupported,
        .invalid_parameter => error.InvalidParameter,
        .out_of_resources => error.OutOfResources,
        .no_mapping => error.NoMapping,
        .device_error => error.DeviceError,
        .already_started => error.AlreadyStarted,
        .access_denied => error.AccessDenied,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn lookupError(s: Status) LookupError!void {
    return switch (s) {
        .success => {},
        .not_started => error.NotStarted,
        .invalid_parameter => error.InvalidParameter,
        .no_mapping => error.NoMapping,
        .out_of_resources => error.OutOfResources,
        .unsupported => error.Unsupported,
        .already_started => error.AlreadyStarted,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn updateDnsCacheError(s: Status) UpdateDnsCacheError!void {
    return switch (s) {
        .success => {},
        .invalid_parameter => error.InvalidParameter,
        .out_of_resources => error.OutOfResources,
        .access_denied => error.AccessDenied,
        else => uefi.unexpectedStatus(s),
    };
}

/// `EFI_NOT_READY`, nothing to move, is no error.
pub fn pollError(s: Status) PollError!void {
    return switch (s) {
        .success, .not_ready => {},
        .invalid_parameter => error.InvalidParameter,
        .not_started => error.NotStarted,
        .device_error => error.DeviceError,
        .timeout => error.Timeout,
        else => uefi.unexpectedStatus(s),
    };
}

pub fn cancelError(s: Status) CancelError!void {
    return switch (s) {
        .success => {},
        .invalid_parameter => error.InvalidParameter,
        .not_started => error.NotStarted,
        .not_found => error.NotFound,
        else => uefi.unexpectedStatus(s),
    };
}

/// `EFI_DNS4_PROTOCOL` or `EFI_DNS6_PROTOCOL`, over addresses `A`.
pub fn Protocol(comptime A: type, comptime ConfigData: type, comptime protocol_guid: uefi.Guid) type {
    return extern struct {
        /// Not bound: the driver allocates the lists in its mode data.
        _get_mode_data: *const anyopaque,
        _configure: *const fn (*const Self, ?*const ConfigData) callconv(uefi.cc) Status,
        _host_name_to_ip: *const fn (*const Self, [*:0]const u16, *Token) callconv(uefi.cc) Status,
        _ip_to_host_name: *const fn (*const Self, A, *Token) callconv(uefi.cc) Status,
        _general_lookup: *const fn (*const Self, [*:0]const u8, u16, u16, *Token) callconv(uefi.cc) Status,
        _update_dns_cache: *const fn (*const Self, bool, bool, CacheEntry(A)) callconv(uefi.cc) Status,
        _poll: *const fn (*const Self) callconv(uefi.cc) Status,
        _cancel: *const fn (*const Self, ?*Token) callconv(uefi.cc) Status,

        const Self = @This();
        pub const guid align(8) = protocol_guid;
        pub const Config = ConfigData;
        pub const Token = CompletionToken(A);

        /// Configures the instance, or with null resets it.
        pub fn configure(self: *const Self, config: ?*const Config) ConfigureError!void {
            return configureError(self._configure(self, config));
        }

        /// Starts resolving `name`; the token's event signals with `h2a` set.
        pub fn hostNameToIp(self: *const Self, name: [*:0]const u16, token: *Token) LookupError!void {
            return lookupError(self._host_name_to_ip(self, name, token));
        }

        /// Starts a reverse lookup; the token's event signals with `a2h` set.
        pub fn ipToHostName(self: *const Self, address: A, token: *Token) LookupError!void {
            return lookupError(self._ip_to_host_name(self, address, token));
        }

        /// Starts a query for `qtype` records of `qname`; the token's event
        /// signals with `glookup` set.
        pub fn generalLookup(self: *const Self, qname: [*:0]const u8, qtype: u16, qclass: u16, token: *Token) LookupError!void {
            return lookupError(self._general_lookup(self, qname, qtype, qclass, token));
        }

        /// Adds an entry to the cache, or with `delete` removes it.
        pub fn updateDnsCache(self: *const Self, delete: bool, override: bool, entry: CacheEntry(A)) UpdateDnsCacheError!void {
            return updateDnsCacheError(self._update_dns_cache(self, delete, override, entry));
        }

        pub fn poll(self: *const Self) PollError!void {
            return pollError(self._poll(self));
        }

        /// Cancels `token`, or with null every queued one.
        pub fn cancel(self: *const Self, token: ?*Token) CancelError!void {
            return cancelError(self._cancel(self, token));
        }
    };
}
