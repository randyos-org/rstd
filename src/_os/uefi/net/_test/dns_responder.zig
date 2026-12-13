//! A DNS server for the network tests, on one of the rig's peers: it answers
//! each A query (IPv4) or AAAA query (IPv6) with one fixed address. It runs
//! in its receive token's notify function, so it serves while the test waits
//! on something else.

const std = @import("std");
const service_bindings = @import("../service_bindings.zig");
const udp4 = @import("../udp4.zig");

const uefi = std.os.uefi;
const BootServices = uefi.tables.BootServices;

pub fn Responder(comptime family: enum { ip4, ip6 }) type {
    return struct {
        bs: *BootServices,
        proto: *P,
        child: uefi.Handle,
        sb: *Sb,
        answer: [address_len]u8,
        rx_token: P.CompletionToken = undefined,
        tx_token: P.CompletionToken = undefined,
        tx: Tx = undefined,
        session: P.SessionData = undefined,
        reply: [512]u8 = undefined,
        tx_busy: bool = false,
        stopping: bool = false,
        /// Queries answered.
        answered: u32 = 0,

        const Self = @This();
        const P = switch (family) {
            .ip4 => udp4.Udp4,
            .ip6 => uefi.protocol.Udp6,
        };
        const Sb = switch (family) {
            .ip4 => service_bindings.Udp4,
            .ip6 => service_bindings.Udp6,
        };
        const Tx = switch (family) {
            .ip4 => P.TransmitData,
            .ip6 => extern struct { data: P.TransmitData, fragment: P.Fragment },
        };
        const address_len = switch (family) {
            .ip4 => 4,
            .ip6 => 16,
        };
        /// A or AAAA.
        const qtype: u16 = switch (family) {
            .ip4 => 1,
            .ip6 => 28,
        };

        /// Serves on port 53 of `local`, `interface`'s address.
        pub fn start(self: *Self, bs: *BootServices, interface: uefi.Handle, local: [address_len]u8, answer: [address_len]u8) !void {
            const sb = (try bs.handleProtocol(Sb, interface)) orelse return error.TestUnexpectedResult;
            const child = try sb.createChild();
            errdefer sb.destroyChild(child) catch {};
            const proto = (try bs.handleProtocol(P, child)) orelse return error.TestUnexpectedResult;
            switch (family) {
                .ip4 => try proto.configure(&.{ .use_default_address = false, .station_address = .{ .address = local }, .subnet_mask = .{ .address = .{ 255, 255, 255, 0 } }, .station_port = 53 }),
                .ip6 => try proto.configure(&.{ .accept_promiscuous = false, .accept_any_port = false, .allow_duplicate_port = false, .traffic_class = 0, .hop_limit = 64, .receive_timeout = 0, .transmit_timeout = 0, .station_address = local, .station_port = 53, .remote_address = @splat(0), .remote_port = 0 }),
            }
            self.* = .{ .bs = bs, .proto = proto, .child = child, .sb = sb, .answer = answer };
            const rx_event = try bs.createEvent(.{ .signal = true }, .{ .tpl = .callback, .function = &onReceive, .context = self });
            self.rx_token = .{ .event = rx_event, .status = undefined, .packet = .{ .rx_data = undefined } };
            self.tx_token = .{ .event = try bs.createEvent(.{}, .{}), .status = undefined, .packet = .{ .tx_data = undefined } };
            try self.proto.receive(&self.rx_token);
        }

        pub fn stop(self: *Self) void {
            self.stopping = true;
            self.proto.configure(null) catch {};
            self.sb.destroyChild(self.child) catch {};
            self.bs.closeEvent(self.rx_token.event) catch {};
            self.bs.closeEvent(self.tx_token.event) catch {};
        }

        fn onReceive(_: uefi.Event, context: ?*anyopaque) callconv(uefi.cc) void {
            const self: *Self = @ptrCast(@alignCast(context));
            if (self.stopping) return;
            if (status(self.rx_token) == .success) self.serve();
            self.proto.receive(&self.rx_token) catch {};
        }

        /// Answers the datagram in `rx_token`, unless the last answer is
        /// still going out (the client asks again).
        fn serve(self: *Self) void {
            const rx = switch (family) {
                .ip4 => self.rx_token.packet.rx_data orelse return,
                .ip6 => self.rx_token.packet.rx_data,
            };
            defer self.bs.signalEvent(rx.recycle_signal) catch {};
            if (self.tx_busy and !(self.bs.checkEvent(self.tx_token.event) catch false)) return;
            const fragments = switch (family) {
                .ip4 => rx.fragments(),
                .ip6 => rx.getFragments(),
            };
            if (fragments.len != 1) return;
            const len = self.build(fragments[0].fragment_buffer[0..fragments[0].fragment_length]) orelse return;
            const source = switch (family) {
                .ip4 => rx.session,
                .ip6 => rx.udp6_session,
            };
            self.session = std.mem.zeroes(P.SessionData);
            self.session.destination_address = source.source_address;
            self.session.destination_port = source.source_port;
            const fragment: P.Fragment = .{ .fragment_length = @intCast(len), .fragment_buffer = &self.reply };
            self.tx = switch (family) {
                .ip4 => .{ .session = &self.session, .data_length = @intCast(len), .fragment = fragment },
                .ip6 => .{ .data = .{ .udp6_session_data = &self.session, .data_length = @intCast(len), .fragment_count = 1 }, .fragment = fragment },
            };
            self.tx_token.packet = .{ .tx_data = switch (family) {
                .ip4 => &self.tx,
                .ip6 => &self.tx.data,
            } };
            self.proto.transmit(&self.tx_token) catch return;
            self.tx_busy = true;
            self.answered += 1;
        }

        /// The answer to `query` in `reply`, its length; null if it is no
        /// query this serves.
        fn build(self: *Self, query: []const u8) ?usize {
            if (query.len < 12 or query.len > 256 or query[2] & 0x80 != 0) return null;
            var i: usize = 12;
            while (i < query.len and query[i] != 0) i += @as(usize, query[i]) + 1;
            const end = i + 5;
            if (end > query.len) return null;
            const asked = std.mem.readInt(u16, query[i + 1 ..][0..2], .big);
            @memcpy(self.reply[0..end], query[0..end]);
            // a response, recursion as asked and available, no error
            self.reply[2] = 0x80 | (query[2] & 0x01);
            self.reply[3] = 0x80;
            std.mem.writeInt(u16, self.reply[4..6], 1, .big);
            std.mem.writeInt(u16, self.reply[6..8], @intFromBool(asked == qtype), .big);
            @memset(self.reply[8..12], 0);
            if (asked != qtype) return end;
            // the question's name, by pointer; class IN; a minute
            const record = [_]u8{ 0xc0, 0x0c, 0, @intCast(qtype), 0, 1, 0, 0, 0, 60, 0, address_len };
            @memcpy(self.reply[end..][0..record.len], &record);
            @memcpy(self.reply[end + record.len ..][0..address_len], &self.answer);
            return end + record.len + address_len;
        }

        fn status(token: P.CompletionToken) uefi.Status {
            return switch (family) {
                .ip4 => token.status,
                .ip6 => @fromBackingInt(@intCast(token.status)),
            };
        }
    };
}
