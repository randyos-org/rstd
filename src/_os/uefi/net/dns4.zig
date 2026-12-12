//! `EFI_DNS4_PROTOCOL` (UEFI 2.10, section 29.4.2), which std lacks; a child
//! of the DNS4 service binding (`service_bindings.Dns4`).

const std = @import("std");
const dns = @import("dns.zig");

const uefi = std.os.uefi;
const Ipv4Address = uefi.Ipv4Address;

pub const Dns4 = dns.Protocol(Ipv4Address, Config, .{
    .time_low = 0xae3d28cc,
    .time_mid = 0xe05b,
    .time_high_and_version = 0x4fa1,
    .clock_seq_high_and_reserved = 0xa0,
    .clock_seq_low = 0x11,
    .node = [_]u8{ 0x7e, 0xb5, 0x5a, 0x3f, 0x14, 0x01 },
});

/// `EFI_DNS4_CONFIG_DATA`; with no servers the driver asks DHCP for them,
/// and zero retries take its defaults.
pub const Config = extern struct {
    dns_server_list_count: usize = 0,
    dns_server_list: ?[*]const Ipv4Address = null,
    use_default_setting: bool = true,
    enable_dns_cache: bool = true,
    /// UDP
    protocol: u8 = 17,
    station_ip: Ipv4Address = .{ .address = @splat(0) },
    subnet_mask: Ipv4Address = .{ .address = @splat(0) },
    local_port: u16 = 0,
    retry_count: u32 = 0,
    retry_interval: u32 = 0,
};
