//! The UEFI `Io`'s `netLookup`: a numeric address as it is, a name over the
//! DNS4 and DNS6 bindings, asking each interface's DNS servers in turn until
//! one answers (#824).

const std = @import("std");
const state = @import("../state.zig");
const iface = @import("iface.zig");
const wait = @import("wait.zig");
const dns = @import("../../net/dns.zig");
const dns4 = @import("../../net/dns4.zig");
const dns6 = @import("../../net/dns6.zig");
const ip4_config2 = @import("../../net/ip4_config2.zig");
const ip6_config = @import("../../net/ip6_config.zig");
const service_bindings = @import("../../net/service_bindings.zig");
const addr = @import("addr.zig");

const Io = std.Io;
const uefi = std.os.uefi;
const net = Io.net;
const HostName = net.HostName;

/// How long one interface's servers get to answer.
const answer_wait_ms = 10_000;
const max_servers = 8;

pub fn netLookup(_: ?*anyopaque, host_name: HostName, resolved: *Io.Queue(HostName.LookupResult), options: HostName.LookupOptions) HostName.LookupError!void {
    defer resolved.close(state.io_inst);
    lookup(host_name, resolved, options) catch |e| switch (e) {
        error.Closed => unreachable, // `resolved` must stay open until `netLookup` returns
        else => |x| return x,
    };
}

fn lookup(host_name: HostName, resolved: *Io.Queue(HostName.LookupResult), options: HostName.LookupOptions) (HostName.LookupError || Io.QueueClosedError)!void {
    const io = state.io_inst;
    const name = host_name.bytes;
    if (net.IpAddress.parseIp6(name, options.port)) |a| {
        if (options.family == .ip4) return error.UnknownHostName;
        try resolved.putOne(io, .{ .address = a });
    } else |_| if (net.IpAddress.parseIp4(name, options.port)) |a| {
        if (options.family == .ip6) return error.UnknownHostName;
        try resolved.putOne(io, .{ .address = a });
    } else |_| {
        var wide: [HostName.max_len + 1]u16 = undefined;
        for (name, 0..) |c, i| wide[i] = if (c < 0x80) c else return error.UnknownHostName;
        wide[name.len] = 0;
        const z = wide[0..name.len :0];
        const v4 = options.family != .ip6 and try ask(.ip4, z, resolved, options.port);
        const v6 = options.family != .ip4 and try ask(.ip6, z, resolved, options.port);
        if (!v4 and !v6) return error.UnknownHostName;
    }
    if (options.canonical_name_buffer) |buf| {
        @memcpy(buf[0..name.len], name);
        try resolved.putOne(io, .{ .canonical_name = .{ .bytes = buf[0..name.len] } });
    }
}

/// Asks the interfaces in turn for `family`'s addresses of `name`; whether
/// one answered.
fn ask(comptime family: net.IpAddress.Family, name: [*:0]const u16, resolved: *Io.Queue(HostName.LookupResult), port: u16) (HostName.LookupError || Io.QueueClosedError)!bool {
    try iface.ensureUp();
    const bs = state.bootServices() orelse return error.NetworkDown;
    const D = switch (family) {
        .ip4 => dns4.Dns4,
        .ip6 => dns6.Dns6,
    };
    const Sb = switch (family) {
        .ip4 => service_bindings.Dns4,
        .ip6 => service_bindings.Dns6,
    };
    for (iface.interfaces(), 1..) |h, index| {
        var servers_buf: [max_servers]Server(family) = undefined;
        const servers = dnsServers(family, h, &servers_buf);
        if (servers.len == 0) continue;
        const sb = (bs.handleProtocol(Sb, h) catch continue) orelse continue;
        const child = sb.createChild() catch continue;
        defer sb.destroyChild(child) catch {};
        const d = (bs.handleProtocol(D, child) catch continue) orelse continue;
        const config: D.Config = switch (family) {
            .ip4 => .{ .dns_server_list_count = servers.len, .dns_server_list = servers.ptr },
            .ip6 => .{ .dns_server_count = @intCast(servers.len), .dns_server_list = servers.ptr },
        };
        d.configure(&config) catch continue;
        defer d.configure(null) catch {};

        const ev = wait.create() catch return error.SystemResources;
        defer wait.destroy(ev);
        var token: D.Token = .{ .event = ev };
        d.hostNameToIp(name, &token) catch continue;
        wait.event(d, ev, wait.after(answer_wait_ms)) catch {
            d.cancel(&token) catch {};
            continue;
        };
        if (token.status != .success) continue;
        const data = token.rsp_data.h2a orelse continue;
        defer dns.freeHostToAddr(bs, data);
        for (data.ip_list[0..data.ip_count]) |a| try resolved.putOne(state.io_inst, .{ .address = switch (family) {
            .ip4 => addr.fromV4(a, port),
            .ip6 => addr.fromV6(a, port, if (addr.isLinkLocal6(a.address)) .{ .index = @intCast(index) } else .none),
        } });
        if (data.ip_count != 0) return true;
    }
    return false;
}

fn Server(comptime family: net.IpAddress.Family) type {
    return switch (family) {
        .ip4 => uefi.Ipv4Address,
        .ip6 => uefi.Ipv6Address,
    };
}

/// The interface's DNS servers, from DHCP or set; none if it has no
/// configuration for `family`.
fn dnsServers(comptime family: net.IpAddress.Family, h: uefi.Handle, buf: []Server(family)) []const Server(family) {
    const Config = switch (family) {
        .ip4 => ip4_config2.Ip4Config2,
        .ip6 => ip6_config.Ip6Config,
    };
    const bs = state.bootServices() orelse return buf[0..0];
    const cfg = (bs.handleProtocol(Config, h) catch return buf[0..0]) orelse return buf[0..0];
    return cfg.dnsServers(buf) catch buf[0..0];
}
