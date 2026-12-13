//! The network interfaces the UEFI `Io` uses: each NIC the firmware's stack
//! drives, the i-th of them `Interface` index i + 1. The first network call
//! brings the stack up and puts interfaces with no address on DHCP (#822).

const std = @import("std");
const state = @import("../state.zig");
const addr = @import("addr.zig");
const wait = @import("wait.zig");
const stack = @import("../../net/stack.zig");
const ip4_config2 = @import("../../net/ip4_config2.zig");
const ip6_config = @import("../../net/ip6_config.zig");

const uefi = std.os.uefi;
const net = std.Io.net;
const Ip4Config2 = ip4_config2.Ip4Config2;
const Ip6Config = ip6_config.Ip6Config;

const max_interfaces = 8;
/// How long a route waits for DHCP or address detection to give one.
const address_wait_ms = 10_000;

var up = false;
var handles: [max_interfaces]uefi.Handle = undefined;
var count: usize = 0;

/// The interfaces, in `Interface` index order.
pub fn interfaces() []const uefi.Handle {
    return handles[0..count];
}

/// An interface and the local address to use on it.
pub fn Route(comptime A: type) type {
    return struct { interface: uefi.Handle, index: u32, local: A, mask: A = undefined };
}

pub fn ensureUp() error{NetworkDown}!void {
    if (up) return;
    const bs = state.bootServices() orelse return error.NetworkDown;
    stack.connectAll(bs) catch return error.NetworkDown;
    const hs = (bs.locateHandleBuffer(.{ .by_protocol = &Ip4Config2.guid }) catch return error.NetworkDown) orelse return error.NetworkDown;
    defer bs.freePool(@ptrCast(hs.ptr)) catch {};
    count = @min(hs.len, max_interfaces);
    @memcpy(handles[0..count], hs[0..count]);
    var buf: InfoBuf align(8) = undefined;
    for (handles[0..count]) |h| {
        const cfg = config4(h) orelse continue;
        const policy = cfg.getPolicy() catch continue;
        const info = cfg.interfaceInfo(&buf) catch continue;
        if (policy == .static and addr.isZero(&info.station_address.address)) cfg.setPolicy(.dhcp) catch {};
    }
    up = true;
}

/// Where to reach `dest` from: an interface on its subnet, else one with
/// a gateway.
pub fn route4(dest: [4]u8) error{ NetworkUnreachable, NetworkDown }!Route(uefi.Ipv4Address) {
    try ensureUp();
    const end = wait.after(address_wait_ms);
    while (true) {
        var buf: InfoBuf align(8) = undefined;
        var gatewayed: ?Route(uefi.Ipv4Address) = null;
        for (handles[0..count], 1..) |h, i| {
            const info = (config4(h) orelse continue).interfaceInfo(&buf) catch continue;
            const local = info.station_address.address;
            if (addr.isZero(&local) or std.mem.eql(u8, &local, &dest)) continue;
            const r: Route(uefi.Ipv4Address) = .{ .interface = h, .index = @intCast(i), .local = info.station_address, .mask = info.subnet_mask };
            if (addr.sameSubnet4(local, dest, info.subnet_mask.address)) return r;
            if (gatewayed == null and hasGateway(info)) gatewayed = r;
        }
        if (gatewayed) |r| return r;
        if (!pause(end)) return error.NetworkUnreachable;
    }
}

/// The interface with address `local`, or with none the first that has one.
pub fn local4(local: [4]u8) error{ AddressUnavailable, NetworkDown }!Route(uefi.Ipv4Address) {
    try ensureUp();
    const any = addr.isZero(&local);
    const end = wait.after(address_wait_ms);
    while (true) {
        var buf: InfoBuf align(8) = undefined;
        for (handles[0..count], 1..) |h, i| {
            const info = (config4(h) orelse continue).interfaceInfo(&buf) catch continue;
            const a = info.station_address.address;
            if (addr.isZero(&a)) continue;
            if (any or std.mem.eql(u8, &a, &local))
                return .{ .interface = h, .index = @intCast(i), .local = info.station_address, .mask = info.subnet_mask };
        }
        if (!pause(end)) return error.AddressUnavailable;
    }
}

/// Where to reach `dest` from: its scope's interface, else the first with
/// an address of its kind (link-local or not).
pub fn route6(dest: net.Ip6Address) error{ NetworkUnreachable, NetworkDown }!Route(uefi.Ipv6Address) {
    try ensureUp();
    const link = addr.isLinkLocal6(dest.bytes);
    return find6(dest.interface.index, null, link) orelse error.NetworkUnreachable;
}

/// The interface with address `local` (on its scope's interface, if it
/// names one), or with none the first that has a link-local one.
pub fn local6(local: net.Ip6Address) error{ AddressUnavailable, NetworkDown }!Route(uefi.Ipv6Address) {
    try ensureUp();
    const want: ?[16]u8 = if (addr.isZero(&local.bytes)) null else local.bytes;
    return find6(local.interface.index, want, want == null or addr.isLinkLocal6(local.bytes)) orelse error.AddressUnavailable;
}

/// The first interface (`index`'s alone, unless 0) with an IPv6 address
/// that is `want`, or else is link-local or not as `link` says.
fn find6(index: u32, want: ?[16]u8, link: bool) ?Route(uefi.Ipv6Address) {
    const end = wait.after(address_wait_ms);
    while (true) {
        var buf: InfoBuf align(8) = undefined;
        for (handles[0..count], 1..) |h, i| {
            if (index != 0 and index != i) continue;
            const info = (config6(h) orelse continue).interfaceInfo(&buf) catch continue;
            for (info.addresses()) |a| {
                const fits = if (want) |w| std.mem.eql(u8, &a.address, &w) else addr.isLinkLocal6(a.address) == link;
                if (fits) return .{ .interface = h, .index = @intCast(i), .local = addr.v6(a.address) };
            }
        }
        if (!pause(end)) return null;
    }
}

/// Waits a little for addresses to come, false once `end` has passed.
fn pause(end: wait.Deadline) bool {
    if (wait.passed(end)) return false;
    wait.stall(10_000);
    return true;
}

pub fn netInterfaceName(_: ?*anyopaque, interface: net.Interface) net.Interface.NameError!net.Interface.Name {
    ensureUp() catch return error.InterfaceNotFound;
    if (interface.index == 0 or interface.index > count) return error.InterfaceNotFound;
    var buf: InfoBuf align(8) = undefined;
    const cfg = config4(handles[interface.index - 1]) orelse return error.InterfaceNotFound;
    const info = cfg.interfaceInfo(&buf) catch return error.InterfaceNotFound;
    var name: [info.name.len]u8 = undefined;
    const n = ascii(&info.name, &name);
    return net.Interface.Name.fromSlice(name[0..n]) catch error.NameTooLong;
}

pub fn netInterfaceNameResolve(_: ?*anyopaque, name: *const net.Interface.Name) net.Interface.Name.ResolveError!net.Interface {
    ensureUp() catch return error.InterfaceNotFound;
    var buf: InfoBuf align(8) = undefined;
    for (handles[0..count], 1..) |h, i| {
        const info = (config4(h) orelse continue).interfaceInfo(&buf) catch continue;
        var bytes: [info.name.len]u8 = undefined;
        if (std.mem.eql(u8, bytes[0..ascii(&info.name, &bytes)], name.toSlice())) return .{ .index = @intCast(i) };
    }
    return error.InterfaceNotFound;
}

/// `interface`'s index, 0 if it is none of the `Io`'s.
pub fn indexOf(interface: uefi.Handle) u32 {
    ensureUp() catch return 0;
    for (handles[0..count], 1..) |h, i| if (h == interface) return @intCast(i);
    return 0;
}

const InfoBuf = [1024]u8;

/// A firmware interface name's UTF-16 as ASCII, up to its NUL; the length.
fn ascii(name: []const u16, out: []u8) usize {
    for (name, 0..) |c, i| {
        if (c == 0) return i;
        out[i] = if (c < 0x80) @intCast(c) else '?';
    }
    return name.len;
}

/// `EFI_IP4_ROUTE_TABLE`.
const Route4Entry = extern struct { subnet: uefi.Ipv4Address, mask: uefi.Ipv4Address, gateway: uefi.Ipv4Address };

fn hasGateway(info: *const Ip4Config2.InterfaceInfo) bool {
    const table: [*]const Route4Entry = @ptrCast(@alignCast(info.route_table orelse return false));
    for (table[0..info.route_table_size]) |r| if (!addr.isZero(&r.gateway.address)) return true;
    return false;
}

fn config4(h: uefi.Handle) ?*Ip4Config2 {
    const bs = state.bootServices() orelse return null;
    return bs.handleProtocol(Ip4Config2, h) catch null;
}

fn config6(h: uefi.Handle) ?*Ip6Config {
    const bs = state.bootServices() orelse return null;
    return bs.handleProtocol(Ip6Config, h) catch null;
}
