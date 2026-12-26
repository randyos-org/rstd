//! The UEFI `Io`'s UDP: `netBindIp` for datagram sockets over the UDP4 and
//! UDP6 bindings, and the send and receive operations `operate.zig` hands
//! on (#823). Each receive takes one datagram.

const std = @import("std");
const state = @import("../state.zig");
const addr = @import("addr.zig");
const iface = @import("iface.zig");
const sockets = @import("sockets.zig");
const wait = @import("wait.zig");
const service_bindings = @import("../../net/service_bindings.zig");
const udp4 = @import("../../net/udp4.zig");

const Io = std.Io;
const uefi = std.os.uefi;
const net = Io.net;

/// A bound UDP instance.
pub fn Conn(comptime family: net.IpAddress.Family) type {
    return struct {
        proto: *P,
        child: uefi.Handle,
        sb: *Sb,
        /// The interface's `Io` index, the scope of link-local senders.
        index: u32,

        const Self = @This();
        pub const P = switch (family) {
            .ip4 => udp4.Udp4,
            .ip6 => uefi.protocol.Udp6,
        };
        const Sb = switch (family) {
            .ip4 => service_bindings.Udp4,
            .ip6 => service_bindings.Udp6,
        };
        /// The transmit data with its one fragment after it.
        const Tx = switch (family) {
            .ip4 => P.TransmitData,
            .ip6 => extern struct { data: P.TransmitData, fragment: P.Fragment },
        };
        const entry_tag: std.meta.Tag(sockets.Entry) = switch (family) {
            .ip4 => .udp4,
            .ip6 => .udp6,
        };

        fn open(interface: uefi.Handle, index: u32, config: *const P.Config) error{ NetworkDown, AddressInUse, AddressUnavailable, SystemResources }!Self {
            const bs = state.bootServices() orelse return error.NetworkDown;
            const sb = (bs.handleProtocol(Sb, interface) catch return error.NetworkDown) orelse return error.NetworkDown;
            const child = sb.createChild() catch return error.SystemResources;
            errdefer sb.destroyChild(child) catch {};
            const proto = (bs.handleProtocol(P, child) catch return error.NetworkDown) orelse return error.NetworkDown;
            proto.configure(config) catch |e| return switch (e) {
                error.NoMapping => error.AddressUnavailable,
                error.AccessDenied => error.AddressInUse,
                error.OutOfResources => error.SystemResources,
                else => error.NetworkDown,
            };
            return .{ .proto = proto, .child = child, .sb = sb, .index = index };
        }

        fn discard(c: *Self) void {
            c.proto.configure(null) catch {};
            c.sb.destroyChild(c.child) catch {};
        }

        pub fn close(c: *Self) void {
            c.discard();
        }

        /// A datagram socket has no stream to end.
        pub fn shutdown(_: *Self, _: net.ShutdownHow) net.ShutdownError!void {}

        /// The socket for `c`, its local address the instance's.
        fn socket(c: Self) error{SystemResources}!net.Socket {
            var config: P.Config = undefined;
            // the configuration alone: the IP mode data would allocate
            if (c.proto._get_mode_data(c.proto, &config, null, null, null) != .success) return error.SystemResources;
            const h = try sockets.alloc(@unionInit(sockets.Entry, @tagName(entry_tag), c));
            return .{ .handle = h, .address = switch (family) {
                .ip4 => addr.fromV4(config.station_address, config.station_port),
                .ip6 => addr.fromV6(addr.v6(config.station_address), config.station_port, .none),
            } };
        }

        pub fn send(c: *Self, messages: []net.OutgoingMessage) Io.Operation.NetSend.Result {
            for (messages, 0..) |m, i| c.sendOne(m) catch |e| return .{ e, i };
            return .{ null, messages.len };
        }

        fn sendOne(c: *Self, m: net.OutgoingMessage) Io.Operation.NetSend.Error!void {
            if (m.data_len > std.math.maxInt(u32)) return error.MessageOversize;
            if (std.meta.activeTag(m.address.*) != family) return error.AddressFamilyUnsupported;
            const data: []u8 = @constCast(m.data_ptr[0..m.data_len]);
            const fragment: P.Fragment = .{ .fragment_length = @intCast(data.len), .fragment_buffer = data.ptr };
            var session: P.SessionData = undefined;
            @memset(std.mem.asBytes(&session), 0);
            switch (family) {
                .ip4 => {
                    session.destination_address = addr.v4(m.address.ip4.bytes);
                    session.destination_port = m.address.ip4.port;
                },
                .ip6 => {
                    session.destination_address = m.address.ip6.bytes;
                    session.destination_port = m.address.ip6.port;
                },
            }
            var tx: Tx = switch (family) {
                .ip4 => .{ .session = &session, .data_length = fragment.fragment_length, .fragment = fragment },
                .ip6 => .{ .data = .{ .udp6_session_data = &session, .data_length = fragment.fragment_length, .fragment_count = 1 }, .fragment = fragment },
            };
            const ev = try wait.create();
            defer wait.destroy(ev);
            var token: P.CompletionToken = .{ .event = ev, .status = undefined, .packet = .{ .tx_data = switch (family) {
                .ip4 => &tx,
                .ip6 => &tx.data,
            } } };
            c.proto.transmit(&token) catch |e| return switch (e) {
                error.BadBufferSize => error.MessageOversize,
                error.NotFound => error.NetworkUnreachable,
                error.AccessDenied => error.AccessDenied,
                error.OutOfResources => error.SystemResources,
                else => error.NetworkDown,
            };
            try wait.forever(c.proto, ev);
            return switch (status(token)) {
                .success => {},
                .network_unreachable => error.NetworkUnreachable,
                .host_unreachable, .icmp_error => error.HostUnreachable,
                .port_unreachable => error.ConnectionRefused,
                else => |s| uefi.unexpectedStatus(s),
            };
        }

        pub fn receive(c: *Self, messages: []net.IncomingMessage, data: []u8) Io.Operation.NetReceive.Result {
            if (messages.len == 0) return .{ null, 0 };
            c.receiveOne(&messages[0], data) catch |e| return .{ e, 0 };
            return .{ null, 1 };
        }

        /// Waits for a datagram, copying what fits of it into `data`.
        fn receiveOne(c: *Self, m: *net.IncomingMessage, data: []u8) Io.Operation.NetReceive.Error!void {
            const ev = try wait.create();
            defer wait.destroy(ev);
            var token: P.CompletionToken = .{ .event = ev, .status = undefined, .packet = .{ .rx_data = undefined } };
            c.proto.receive(&token) catch |e| return switch (e) {
                error.OutOfResources => error.SystemResources,
                error.NotStarted, error.NoMapping => error.SocketUnconnected,
                else => error.NetworkDown,
            };
            try wait.forever(c.proto, ev);
            switch (status(token)) {
                .success => {},
                .icmp_error, .port_unreachable => return error.PortUnreachable,
                .network_unreachable, .host_unreachable => return error.NetworkDown,
                else => |s| return uefi.unexpectedStatus(s),
            }
            const rx: *P.ReceiveData = switch (family) {
                .ip4 => token.packet.rx_data orelse return error.NetworkDown,
                .ip6 => token.packet.rx_data,
            };
            defer if (state.bootServices()) |bs| bs.signalEvent(rx.recycle_signal) catch {};
            var n: usize = 0;
            const fragments = switch (family) {
                .ip4 => rx.fragments(),
                .ip6 => rx.getFragments(),
            };
            for (fragments) |f| {
                const k = @min(f.fragment_length, data.len - n);
                @memcpy(data[n..][0..k], f.fragment_buffer[0..k]);
                n += k;
            }
            m.data = data[0..n];
            m.control = m.control[0..0];
            m.flags = .{ .eor = false, .trunc = rx.data_length > n, .ctrunc = false, .oob = false, .errqueue = false };
            m.from = switch (family) {
                .ip4 => addr.fromV4(rx.session.source_address, rx.session.source_port),
                .ip6 => from6(rx.udp6_session.source_address, rx.udp6_session.source_port, c.index),
            };
        }

        fn status(token: P.CompletionToken) uefi.Status {
            return switch (family) {
                .ip4 => token.status,
                .ip6 => @fromBackingInt(@intCast(token.status)),
            };
        }
    };
}

/// A link-local sender's scope is the interface it came in on.
fn from6(bytes: [16]u8, port: u16, index: u32) net.IpAddress {
    return addr.fromV6(addr.v6(bytes), port, if (addr.isLinkLocal6(bytes)) .{ .index = index } else .none);
}

pub fn netBindIp(_: ?*anyopaque, address: *const net.IpAddress, options: net.IpAddress.BindOptions) net.IpAddress.BindError!net.Socket {
    if (options.mode != .dgram) return error.SocketModeUnsupported;
    if (options.protocol) |p| if (p != .udp) return error.ProtocolUnsupportedByAddressFamily;
    switch (address.*) {
        .ip4 => |a| {
            const r = try iface.local4(a.bytes);
            var c = try Conn(.ip4).open(r.interface, r.index, &.{
                .accept_broadcast = options.allow_broadcast,
                .use_default_address = false,
                .station_address = r.local,
                .subnet_mask = r.mask,
                .station_port = a.port,
            });
            errdefer c.discard();
            return c.socket();
        },
        .ip6 => |a| {
            const r = try iface.local6(a);
            var c = try Conn(.ip6).open(r.interface, r.index, &.{
                .accept_promiscuous = false,
                .accept_any_port = false,
                .allow_duplicate_port = false,
                .traffic_class = 0,
                .hop_limit = 64,
                .receive_timeout = 0,
                .transmit_timeout = 0,
                .station_address = r.local.address,
                .station_port = a.port,
                .remote_address = @splat(0),
                .remote_port = 0,
            });
            errdefer c.discard();
            return c.socket();
        },
    }
}
