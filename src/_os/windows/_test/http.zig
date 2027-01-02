const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const http = rstd.windows.http;

const testing = std.testing;
const io = testing.io;
const net = std.Io.net;

const body_len = 200_000;

/// The body `/body` serves: bytes that show where each is.
fn bodyByte(i: usize) u8 {
    return @truncate(i *% 31 +% 7);
}

/// A server on the loopback that answers `count` requests, one per
/// connection, by their paths, and closes each.
const Server = struct {
    server: net.Server,
    count: usize,

    fn port(self: *const Server) u16 {
        return self.server.socket.address.getPort();
    }

    fn run(self: *Server) void {
        const count = self.count;
        const p = self.port();
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const stream = self.server.accept(io) catch return;
            defer stream.close(io);
            answer(stream, p) catch {};
        }
    }

    fn answer(stream: net.Stream, p: u16) !void {
        var rbuf: [4096]u8 = undefined;
        var reader = stream.reader(io, &rbuf);
        const line = try reader.interface.takeDelimiterExclusive('\n');
        // the rest of the request's head
        while (true) {
            const h = try reader.interface.takeDelimiterInclusive('\n');
            if (std.mem.trim(u8, h, "\r\n").len == 0) break;
        }
        var parts = std.mem.splitScalar(u8, line, ' ');
        _ = parts.next();
        const path = parts.next() orelse "/";
        var wbuf: [4096]u8 = undefined;
        var writer = stream.writer(io, &wbuf);
        const w = &writer.interface;
        if (std.mem.eql(u8, path, "/body?x=1")) {
            try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{body_len});
            var i: usize = 0;
            while (i < body_len) : (i += 1) try w.writeByte(bodyByte(i));
        } else if (std.mem.eql(u8, path, "/moved")) {
            try w.print("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:{d}/body?x=1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{p});
        } else {
            try w.writeAll("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        }
        try w.flush();
    }
};

fn startServer(count: usize) !*Server {
    const s = try testing.allocator.create(Server);
    errdefer testing.allocator.destroy(s);
    const address = try net.IpAddress.parseIp4("127.0.0.1", 0);
    s.* = .{ .server = try address.listen(io, .{ .reuse_address = true }), .count = count };
    return s;
}

/// Closing the socket ends an `accept` that waits, should a request not come.
fn stopServer(s: *Server, thread: std.Thread) void {
    s.server.socket.close(io);
    thread.join();
    testing.allocator.destroy(s);
}

const Seen = struct {
    received: u64 = 0,
    total: ?u64 = null,

    fn note(ctx: ?*anyopaque, received: u64, total: ?u64) void {
        const self: *Seen = @ptrCast(@alignCast(ctx));
        self.received = received;
        self.total = total;
    }
};

test "http: a body, a redirect, a status, a limit, a stop" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const s = try startServer(6);
    const thread = try std.Thread.spawn(.{}, Server.run, .{s});
    defer stopServer(s, thread);
    const gpa = testing.allocator;
    const base = try gpa.print("http://127.0.0.1:{d}", .{s.port()});
    defer gpa.free(base);

    // a body in many reads, with its progress
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var seen: Seen = .{};
    const url = try std.mem.concat(gpa, u8, &.{ base, "/body?x=1" });
    defer gpa.free(url);
    try http.get(gpa, url, &out.writer, .{ .limit = body_len, .proxy = .none, .progress = .{ .ctx = &seen, .func = Seen.note } }, null);
    try testing.expectEqual(body_len, out.written().len);
    for (out.written(), 0..) |b, i| try testing.expectEqual(bodyByte(i), b);
    try testing.expectEqual(body_len, seen.received);
    try testing.expectEqual(body_len, seen.total);

    // a redirect is followed
    out.clearRetainingCapacity();
    const moved = try std.mem.concat(gpa, u8, &.{ base, "/moved" });
    defer gpa.free(moved);
    try http.get(gpa, moved, &out.writer, .{ .limit = body_len, .proxy = .none }, null);
    try testing.expectEqual(body_len, out.written().len);

    // a status that is not 200
    var diag: http.Diagnostic = .{};
    const missing = try std.mem.concat(gpa, u8, &.{ base, "/missing" });
    defer gpa.free(missing);
    try testing.expectError(error.BadStatus, http.get(gpa, missing, &out.writer, .{ .limit = 10, .proxy = .none }, &diag));
    try testing.expectEqual(404, diag.status);

    // longer than the limit
    try testing.expectError(error.TooLarge, http.get(gpa, url, &out.writer, .{ .limit = body_len - 1, .proxy = .none }, null));

    // stopped
    var cancel: std.atomic.Value(bool) = .init(true);
    try testing.expectError(error.Canceled, http.get(gpa, url, &out.writer, .{ .limit = body_len, .proxy = .none, .cancel = &cancel }, null));
}

test "http: addresses it does not take" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const gpa = testing.allocator;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try testing.expectError(error.BadUrl, http.get(gpa, "not an address", &out.writer, .{ .limit = 1, .proxy = .none }, null));
    try testing.expectError(error.BadUrl, http.get(gpa, "ftp://127.0.0.1/a", &out.writer, .{ .limit = 1, .proxy = .none }, null));
}
