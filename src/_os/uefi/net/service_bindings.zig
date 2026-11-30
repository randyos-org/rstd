//! The network stack's service bindings that std lacks (UEFI 2.10,
//! chapters 28 to 30): IPv4, TCP over IPv4 and IPv6, UDP over IPv4, and
//! DNS over IPv4 and IPv6.
//! std has `Ip6ServiceBinding` and `Udp6ServiceBinding`.

const std = @import("std");

const uefi = std.os.uefi;
const ServiceBinding = uefi.protocol.ServiceBinding;

pub const Ip4 = ServiceBinding(.{
    .time_low = 0xc51711e7,
    .time_mid = 0xb4bf,
    .time_high_and_version = 0x404a,
    .clock_seq_high_and_reserved = 0xbf,
    .clock_seq_low = 0xb8,
    .node = [_]u8{ 0x0a, 0x04, 0x8e, 0xf1, 0xff, 0xe4 },
});

pub const Udp4 = ServiceBinding(.{
    .time_low = 0x83f01464,
    .time_mid = 0x99bd,
    .time_high_and_version = 0x45e5,
    .clock_seq_high_and_reserved = 0xb3,
    .clock_seq_low = 0x83,
    .node = [_]u8{ 0xaf, 0x63, 0x05, 0xd8, 0xe9, 0xe6 },
});

pub const Tcp4 = ServiceBinding(.{
    .time_low = 0x00720665,
    .time_mid = 0x67eb,
    .time_high_and_version = 0x4a99,
    .clock_seq_high_and_reserved = 0xba,
    .clock_seq_low = 0xf7,
    .node = [_]u8{ 0xd3, 0xc3, 0x3a, 0x1c, 0x7c, 0xc9 },
});

pub const Tcp6 = ServiceBinding(.{
    .time_low = 0xec20eb79,
    .time_mid = 0x6c1a,
    .time_high_and_version = 0x4664,
    .clock_seq_high_and_reserved = 0x9a,
    .clock_seq_low = 0x0d,
    .node = [_]u8{ 0xd2, 0xe4, 0xcc, 0x16, 0xd6, 0x64 },
});

pub const Ip6 = uefi.protocol.Ip6ServiceBinding;
pub const Udp6 = uefi.protocol.Udp6ServiceBinding;

pub const Dns4 = ServiceBinding(.{
    .time_low = 0xb625b186,
    .time_mid = 0xe063,
    .time_high_and_version = 0x44f7,
    .clock_seq_high_and_reserved = 0x89,
    .clock_seq_low = 0x05,
    .node = [_]u8{ 0x6a, 0x74, 0xdc, 0x6f, 0x52, 0xb4 },
});

pub const Dns6 = ServiceBinding(.{
    .time_low = 0x7f1647c8,
    .time_mid = 0xb76e,
    .time_high_and_version = 0x44b2,
    .clock_seq_high_and_reserved = 0xa5,
    .clock_seq_low = 0x65,
    .node = [_]u8{ 0xf7, 0x0f, 0xf1, 0x9c, 0xd1, 0x9e },
});
