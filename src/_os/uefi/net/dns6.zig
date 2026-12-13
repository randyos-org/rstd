//! `EFI_DNS6_PROTOCOL` (UEFI 2.10, section 29.4.3), which std lacks; a child
//! of the DNS6 service binding (`service_bindings.Dns6`).

const std = @import("std");
const dns = @import("dns.zig");

const uefi = std.os.uefi;
const Ipv6Address = uefi.Ipv6Address;

pub const Dns6 = dns.Protocol(Ipv6Address, Config, .{
    .time_low = 0xca37bc1f,
    .time_mid = 0xa327,
    .time_high_and_version = 0x4ae9,
    .clock_seq_high_and_reserved = 0x82,
    .clock_seq_low = 0x8a,
    .node = [_]u8{ 0x8c, 0x40, 0xd8, 0x50, 0x6a, 0x17 },
});

/// `EFI_DNS6_CONFIG_DATA`; an unspecified station address lets the driver
/// pick one, and zero retries take its defaults.
pub const Config = extern struct {
    enable_dns_cache: bool = true,
    /// UDP
    protocol: u8 = 17,
    station_ip: Ipv6Address = .{ .address = @splat(0) },
    local_port: u16 = 0,
    dns_server_count: u32 = 0,
    dns_server_list: ?[*]const Ipv6Address = null,
    retry_count: u32 = 0,
    retry_interval: u32 = 0,
};
