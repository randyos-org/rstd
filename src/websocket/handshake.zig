//! WebSocket's opening handshake on HTTP/1.1 (RFC 6455, section 4): the
//! server's reading of a request, which `std.http.Server` then answers
//! (`Request.respondWebSocket`), and the client's request and its check of
//! the answer.

const std = @import("std");

const Reader = std.Io.Reader;
const Writer = std.Io.Writer;
const Request = std.http.Server.Request;

/// The GUID of section 1.3.
pub const guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

/// `Sec-WebSocket-Accept` for the client's `key`.
pub fn acceptKey(key: []const u8) [28]u8 {
    var sha1 = std.crypto.hash.Sha1.init(.{});
    sha1.update(key);
    sha1.update(guid);
    var digest: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
    sha1.final(&digest);
    var out: [28]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&out, &digest);
    return out;
}

/// The value of `request`'s header `name`, the first where there are
/// several; null where there is none.
pub fn header(request: *const Request, name: []const u8) ?[]const u8 {
    var it = request.iterateHeaders();
    while (it.next()) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) return h.value;
    return null;
}

/// The client's key where `request` asks for a WebSocket of version 13;
/// null for any other request.
pub fn upgradeKey(request: *const Request) ?[]const u8 {
    const key = switch (request.upgradeRequested()) {
        .websocket => |k| k orelse return null,
        .other, .none => return null,
    };
    const v = header(request, "sec-websocket-version") orelse return null;
    if (!std.mem.eql(u8, std.mem.trim(u8, v, " \t"), "13")) return null;
    if (request.head.expect != null) return null;
    return key;
}

pub const ClientError = Writer.Error || Reader.Error || error{
    /// Answered with a status other than 101.
    Refused,
    /// An answer that is not HTTP or does not accept the key.
    NotWebSocket,
};

/// Asks `host` (with its port) for a WebSocket at `path`, `headers` added,
/// and reads the answer's head from `in`. `nonce` is 16 random bytes, new
/// for each connection (section 4.1).
pub fn client(in: *Reader, out: *Writer, host: []const u8, path: []const u8, nonce: [16]u8, headers: []const std.http.Header) ClientError!void {
    var key: [24]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&key, &nonce);
    try out.print("GET {s} HTTP/1.1\r\nHost: {s}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: 13\r\n", .{ path, host, &key });
    for (headers) |h| try out.print("{s}: {s}\r\n", .{ h.name, h.value });
    try out.writeAll("\r\n");
    try out.flush();

    const status_line = try line(in);
    var parts = std.mem.tokenizeScalar(u8, status_line, ' ');
    const version = parts.next() orelse return error.NotWebSocket;
    if (!std.mem.startsWith(u8, version, "HTTP/1.")) return error.NotWebSocket;
    const status = parts.next() orelse return error.NotWebSocket;
    var upgrade = false;
    var accepted = false;
    const want = acceptKey(&key);
    while (true) {
        const h = try line(in);
        if (h.len == 0) break;
        const colon = std.mem.findScalar(u8, h, ':') orelse return error.NotWebSocket;
        const name = std.mem.trim(u8, h[0..colon], " \t");
        const value = std.mem.trim(u8, h[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "upgrade")) upgrade = std.ascii.eqlIgnoreCase(value, "websocket");
        if (std.ascii.eqlIgnoreCase(name, "sec-websocket-accept")) accepted = std.mem.eql(u8, value, &want);
    }
    if (!std.mem.eql(u8, status, "101")) return error.Refused;
    if (!upgrade or !accepted) return error.NotWebSocket;
}

/// A line of the answer's head without its end.
fn line(in: *Reader) ClientError![]const u8 {
    const l = in.takeDelimiterInclusive('\n') catch |err| switch (err) {
        error.StreamTooLong => return error.NotWebSocket,
        error.ReadFailed, error.EndOfStream => |e| return e,
    };
    return std.mem.trimEnd(u8, l, "\r\n");
}

test {
    _ = @import("_test/handshake.zig");
}
