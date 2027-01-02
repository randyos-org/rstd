const std = @import("std");
const rstd = @import("rstd");
const handshake = rstd.websocket.handshake;

const testing = std.testing;
const gpa = testing.allocator;

test "websocket handshake: RFC 6455's accept key" {
    // section 1.3
    try testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", &handshake.acceptKey("dGhlIHNhbXBsZSBub25jZQ=="));
}

/// The client's request as `std.http.Server` reads it, answered by
/// `answer`; then the client reads what it wrote.
fn exchange(nonce: [16]u8, headers: []const std.http.Header, answer: *const fn (*std.http.Server.Request) anyerror!void) !void {
    var request: std.Io.Writer.Allocating = .init(gpa);
    defer request.deinit();
    var unused: [1]u8 = undefined;
    var no_answer: std.Io.Reader = .fixed(&unused);
    try testing.expectError(error.EndOfStream, handshake.client(&no_answer, &request.writer, "127.0.0.1:1234", "/", nonce, headers));

    var server_in: std.Io.Reader = .fixed(request.written());
    var server_out: std.Io.Writer.Allocating = .init(gpa);
    defer server_out.deinit();
    var server: std.http.Server = .init(&server_in, &server_out.writer);
    var req = try server.receiveHead();
    try answer(&req);
    try server_out.writer.flush();

    var discard: std.Io.Writer.Allocating = .init(gpa);
    defer discard.deinit();
    var client_in: std.Io.Reader = .fixed(server_out.written());
    try handshake.client(&client_in, &discard.writer, "127.0.0.1:1234", "/", nonce, headers);
}

fn accept(req: *std.http.Server.Request) anyerror!void {
    const key = handshake.upgradeKey(req) orelse return error.NotAnUpgrade;
    try testing.expectEqualStrings("token", handshake.header(req, "X-Token") orelse "");
    try testing.expect(handshake.header(req, "origin") == null);
    var ws = try req.respondWebSocket(.{ .key = key });
    try ws.flush();
}

fn refuse(req: *std.http.Server.Request) anyerror!void {
    try req.respond("", .{ .status = .unauthorized, .keep_alive = false });
}

fn wrongKey(req: *std.http.Server.Request) anyerror!void {
    _ = handshake.upgradeKey(req) orelse return error.NotAnUpgrade;
    var ws = try req.respondWebSocket(.{ .key = "not the key" });
    try ws.flush();
}

test "websocket handshake: a client's request accepted, refused, or answered with another key" {
    const nonce: [16]u8 = @splat(7);
    const headers = [_]std.http.Header{.{ .name = "X-Token", .value = "token" }};
    try exchange(nonce, &headers, accept);
    try testing.expectError(error.Refused, exchange(nonce, &headers, refuse));
    try testing.expectError(error.NotWebSocket, exchange(nonce, &headers, wrongKey));
}

test "websocket handshake: a request that is not an upgrade" {
    var in: std.Io.Reader = .fixed("GET / HTTP/1.1\r\nHost: a\r\n\r\n");
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var server: std.http.Server = .init(&in, &out.writer);
    const req = try server.receiveHead();
    try testing.expect(handshake.upgradeKey(&req) == null);

    var in2: std.Io.Reader = .fixed("GET / HTTP/1.1\r\nHost: a\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: a\r\nSec-WebSocket-Version: 8\r\n\r\n");
    var server2: std.http.Server = .init(&in2, &out.writer);
    const req2 = try server2.receiveHead();
    try testing.expect(handshake.upgradeKey(&req2) == null);
}
