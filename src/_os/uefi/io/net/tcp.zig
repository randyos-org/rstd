//! The UEFI `Io`'s TCP: `netListenIp` and `netConnectIp` for stream sockets
//! over the TCP4 and TCP6 bindings, and the stream operations `operate.zig`
//! hands on (#822). A wait polls the protocol until its token signals
//! (`wait.zig`).

const std = @import("std");
const state = @import("../state.zig");
const addr = @import("addr.zig");
const iface = @import("iface.zig");
const sockets = @import("sockets.zig");
const wait = @import("wait.zig");
const service_bindings = @import("../../net/service_bindings.zig");
const tcp = @import("../../net/tcp.zig");
const tcp4 = @import("../../net/tcp4.zig");
const tcp6 = @import("../../net/tcp6.zig");

const Io = std.Io;
const uefi = std.os.uefi;
const net = Io.net;

/// How long closing waits for the peer to take what was sent.
const close_wait_ms = 5000;
/// The most one transmit or receive token carries.
const max_chunk = 64 * 1024;

/// An open TCP instance: a listener, or one end of a connection.
pub fn Conn(comptime family: net.IpAddress.Family) type {
    return struct {
        proto: *P,
        child: uefi.Handle,
        sb: *Sb,
        listener: bool,
        closing: bool = false,
        /// Valid while `closing`; the slot keeps it in place for the driver.
        close_token: tcp.CloseToken = undefined,

        const Self = @This();
        pub const P = switch (family) {
            .ip4 => tcp4.Tcp4,
            .ip6 => tcp6.Tcp6,
        };
        const Sb = switch (family) {
            .ip4 => service_bindings.Tcp4,
            .ip6 => service_bindings.Tcp6,
        };

        /// A configured child of `interface`'s service binding.
        fn open(interface: uefi.Handle, config: *const P.Config) error{ NetworkDown, AddressInUse, AddressUnavailable, SystemResources }!Self {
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
            return .{ .proto = proto, .child = child, .sb = sb, .listener = !config.access_point.active };
        }

        fn discard(c: *Self) void {
            c.proto.configure(null) catch {};
            c.sb.destroyChild(c.child) catch {};
        }

        /// The socket for `c`, its local address `config`'s.
        fn socket(c: Self) error{SystemResources}!net.Socket {
            const config = c.proto.getConfig() catch return error.SystemResources;
            const h = try sockets.alloc(@unionInit(sockets.Entry, @tagName(entry_tag), c));
            return .{ .handle = h, .address = local(config) };
        }

        const entry_tag: std.meta.Tag(sockets.Entry) = switch (family) {
            .ip4 => .tcp4,
            .ip6 => .tcp6,
        };

        fn local(config: P.Config) net.IpAddress {
            const ap = config.access_point;
            return switch (family) {
                .ip4 => addr.fromV4(ap.station_address, ap.station_port),
                .ip6 => addr.fromV6(ap.station_address, ap.station_port, .none),
            };
        }

        fn remote(config: P.Config) net.IpAddress {
            const ap = config.access_point;
            return switch (family) {
                .ip4 => addr.fromV4(ap.remote_address, ap.remote_port),
                .ip6 => addr.fromV6(ap.remote_address, ap.remote_port, .none),
            };
        }

        fn connect(c: *Self, end: wait.Deadline) net.IpAddress.ConnectError!void {
            const ev = try wait.create();
            defer wait.destroy(ev);
            var token: tcp.ConnectionToken = .{ .completion = .{ .event = ev } };
            c.proto.connect(&token) catch |e| return switch (e) {
                error.OutOfResources => error.SystemResources,
                else => error.NetworkDown,
            };
            wait.event(c.proto, ev, end) catch |e| {
                c.proto.cancel(&token.completion) catch {};
                return e;
            };
            return switch (token.completion.status) {
                .success => {},
                // edk2 reports a reset answering the SYN as one
                .connection_refused, .connection_reset => error.ConnectionRefused,
                .timeout => error.Timeout,
                .network_unreachable => error.NetworkUnreachable,
                .host_unreachable => error.HostUnreachable,
                else => |s| uefi.unexpectedStatus(s),
            };
        }

        pub fn accept(c: *Self) Io.Operation.NetAccept.Result {
            if (!c.listener) return error.SocketNotListening;
            const ev = try wait.create();
            defer wait.destroy(ev);
            var token: tcp.ListenToken = .{ .completion = .{ .event = ev } };
            c.proto.accept(&token) catch |e| return switch (e) {
                error.OutOfResources => error.SystemResources,
                else => error.NetworkDown,
            };
            try wait.forever(c.proto, ev);
            switch (token.completion.status) {
                .success => {},
                .aborted => return error.ConnectionAborted,
                else => |s| return uefi.unexpectedStatus(s),
            }
            const child = token.new_child orelse return error.ProtocolFailure;
            const bs = state.bootServices() orelse return error.NetworkDown;
            const proto = (bs.handleProtocol(P, child) catch return error.NetworkDown) orelse return error.NetworkDown;
            var conn: Self = .{ .proto = proto, .child = child, .sb = c.sb, .listener = false };
            errdefer conn.discard();
            const config = proto.getConfig() catch return error.NetworkDown;
            const h = try sockets.alloc(@unionInit(sockets.Entry, @tagName(entry_tag), conn));
            return .{ .handle = h, .address = remote(config) };
        }

        /// Into the first of `data` with room; none at the end of stream.
        pub fn read(c: *Self, data: [][]u8) Io.Operation.NetRead.Result {
            if (c.listener) return error.SocketUnconnected;
            const buf = for (data) |d| {
                if (d.len != 0) break d[0..@min(d.len, max_chunk)];
            } else return .{ .data_len = 0 };
            var rx: tcp.ReceiveData = .init(buf);
            const ev = try wait.create();
            defer wait.destroy(ev);
            var token: tcp.IoToken = .{ .completion = .{ .event = ev }, .packet = .{ .rx_data = &rx } };
            c.proto.receive(&token) catch |e| return switch (e) {
                error.ConnectionFin => .{ .data_len = 0 },
                error.NotStarted, error.NoMapping, error.AccessDenied => error.SocketUnconnected,
                error.OutOfResources => error.SystemResources,
                else => error.NetworkDown,
            };
            try wait.forever(c.proto, ev);
            return switch (token.completion.status) {
                .success => .{ .data_len = rx.data_length },
                .connection_fin => .{ .data_len = 0 },
                .connection_reset => error.ConnectionResetByPeer,
                .timeout => error.ConnectionTimedOut,
                else => |s| uefi.unexpectedStatus(s),
            };
        }

        pub fn write(c: *Self, header: []const u8, data: []const []const u8, splat: usize) Io.Operation.NetWrite.Result {
            var n = try c.send(header);
            if (data.len == 0) return n;
            for (data[0 .. data.len - 1]) |d| n += try c.send(d);
            for (0..splat) |_| n += try c.send(data[data.len - 1]);
            return n;
        }

        fn send(c: *Self, bytes: []const u8) Io.Operation.NetWrite.Result {
            if (c.listener) return error.SocketUnconnected;
            var sent: usize = 0;
            while (sent < bytes.len) {
                const chunk = bytes[sent..][0..@min(bytes.len - sent, max_chunk)];
                var tx: tcp.TransmitData = .init(@constCast(chunk));
                tx.push = true;
                const ev = try wait.create();
                defer wait.destroy(ev);
                var token: tcp.IoToken = .{ .completion = .{ .event = ev }, .packet = .{ .tx_data = &tx } };
                c.proto.transmit(&token) catch |e| return switch (e) {
                    error.NetworkUnreachable => error.NetworkUnreachable,
                    error.OutOfResources => error.SystemResources,
                    error.NotStarted, error.NoMapping, error.AccessDenied => error.SocketUnconnected,
                    else => error.NetworkDown,
                };
                try wait.forever(c.proto, ev);
                switch (token.completion.status) {
                    .success => {},
                    .connection_reset => return error.ConnectionResetByPeer,
                    .network_unreachable => return error.NetworkUnreachable,
                    .host_unreachable => return error.HostUnreachable,
                    .timeout => return error.ConnectionTimedOut,
                    else => |s| return uefi.unexpectedStatus(s),
                }
                sent += chunk.len;
            }
            return sent;
        }

        /// Sending ends with a FIN; receiving needs nothing.
        pub fn shutdown(c: *Self, how: net.ShutdownHow) net.ShutdownError!void {
            if (how == .recv or c.closing or c.listener) return;
            const ev = wait.create() catch return error.SystemResources;
            c.close_token = .{ .completion = .{ .event = ev } };
            c.proto.close(&c.close_token) catch |e| {
                wait.destroy(ev);
                return switch (e) {
                    error.NotStarted, error.AccessDenied => error.SocketUnconnected,
                    error.OutOfResources => error.SystemResources,
                    else => error.NetworkDown,
                };
            };
            c.closing = true;
        }

        /// A graceful close: waits a while for the peer to take what was
        /// sent, then drops the instance, which resets what is left.
        pub fn close(c: *Self) void {
            if (!c.listener) c.shutdown(.both) catch {};
            if (c.closing) {
                const end = wait.after(close_wait_ms);
                while (!c.closed() and !wait.passed(end)) {
                    c.proto.poll() catch {};
                    wait.stall(50);
                }
            }
            c.discard();
            if (c.closing) wait.destroy(c.close_token.completion.event);
        }

        /// Whether the peer has acknowledged our FIN, all data before it.
        fn closed(c: *Self) bool {
            const bs = state.bootServices() orelse return true;
            if (bs.checkEvent(c.close_token.completion.event) catch true) return true;
            return switch (c.proto.state() catch return true) {
                .fin_wait2, .time_wait, .closed => true,
                else => false,
            };
        }
    };
}

pub fn netListenIp(_: ?*anyopaque, address: *const net.IpAddress, options: net.IpAddress.ListenOptions) net.IpAddress.ListenError!net.Socket {
    if (options.mode != .stream) return error.SocketModeUnsupported;
    var option: tcp.Option = .{ .max_syn_back_log = options.kernel_backlog };
    switch (address.*) {
        .ip4 => |a| {
            const r = try iface.local4(a.bytes);
            var c = try Conn(.ip4).open(r.interface, &.{ .options = &option, .access_point = .{
                .use_default_address = false,
                .station_address = r.local,
                .subnet_mask = r.mask,
                .station_port = a.port,
                .active = false,
            } });
            errdefer c.discard();
            return c.socket();
        },
        .ip6 => |a| {
            const r = try iface.local6(a);
            var c = try Conn(.ip6).open(r.interface, &.{ .options = &option, .access_point = .{
                .station_address = r.local,
                .station_port = a.port,
                .active = false,
            } });
            errdefer c.discard();
            return c.socket();
        },
    }
}

pub fn netConnectIp(_: ?*anyopaque, address: *const net.IpAddress, options: net.IpAddress.ConnectOptions) net.IpAddress.ConnectError!net.Socket {
    if (options.mode != .stream) return error.SocketModeUnsupported;
    if (options.protocol) |p| if (p != .tcp) return error.ProtocolUnsupportedByAddressFamily;
    const end = wait.deadline(options.timeout);
    switch (address.*) {
        .ip4 => |a| {
            const r = try iface.route4(a.bytes);
            var c = Conn(.ip4).open(r.interface, &.{ .access_point = .{
                .use_default_address = false,
                .station_address = r.local,
                .subnet_mask = r.mask,
                .remote_address = addr.v4(a.bytes),
                .remote_port = a.port,
            } }) catch |e| return connectError(e);
            errdefer c.discard();
            try c.connect(end);
            return c.socket();
        },
        .ip6 => |a| {
            const r = try iface.route6(a);
            var c = Conn(.ip6).open(r.interface, &.{ .access_point = .{
                .station_address = r.local,
                .remote_address = addr.v6(a.bytes),
                .remote_port = a.port,
            } }) catch |e| return connectError(e);
            errdefer c.discard();
            try c.connect(end);
            return c.socket();
        },
    }
}

/// No faster way than the stream writer's own: it reads the file and
/// writes what it read.
pub fn netWriteFile(_: ?*anyopaque, _: net.Socket.Handle, _: []const u8, _: *Io.File.Reader, _: Io.Limit) net.Stream.Writer.WriteFileError!usize {
    return error.Unimplemented;
}

fn connectError(e: anytype) net.IpAddress.ConnectError {
    return switch (e) {
        error.AddressInUse => error.AddressUnavailable,
        else => |x| x,
    };
}
