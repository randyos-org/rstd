//! Conversions between `Io.net`'s addresses and UEFI's.

const std = @import("std");

const uefi = std.os.uefi;
const net = std.Io.net;

pub fn v4(bytes: [4]u8) uefi.Ipv4Address {
    return .{ .address = bytes };
}

pub fn v6(bytes: [16]u8) uefi.Ipv6Address {
    return .{ .address = bytes };
}

pub fn fromV4(a: uefi.Ipv4Address, port: u16) net.IpAddress {
    return .{ .ip4 = .{ .bytes = a.address, .port = port } };
}

pub fn fromV6(a: uefi.Ipv6Address, port: u16, interface: net.Interface) net.IpAddress {
    return .{ .ip6 = .{ .bytes = a.address, .port = port, .interface = interface } };
}

pub fn isZero(bytes: []const u8) bool {
    return std.mem.allEqual(u8, bytes, 0);
}

/// fe80::/10
pub fn isLinkLocal6(bytes: [16]u8) bool {
    return bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80;
}

/// Whether `a` and `b` are on the subnet `mask` gives.
pub fn sameSubnet4(a: [4]u8, b: [4]u8, mask: [4]u8) bool {
    for (a, b, mask) |x, y, m| if (x & m != y & m) return false;
    return true;
}
