//! Tests: JSON-RPC messages written from Zig values and read back.

const std = @import("std");
const rstd = @import("rstd");
const jsonrpc = rstd.jsonrpc;

const testing = std.testing;

test "jsonrpc: requests, notifications and responses written" {
    const gpa = testing.allocator;
    const req = try jsonrpc.request(gpa, .{ .number = 1 }, "initialize", .{ .processId = @as(?i64, null), .rootUri = "file:///x" });
    defer gpa.free(req);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"rootUri\":\"file:///x\"}}", req);
    const note = try jsonrpc.notification(gpa, "initialized", jsonrpc.empty);
    defer gpa.free(note);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"initialized\",\"params\":{}}", note);
    const res = try jsonrpc.response(gpa, .{ .string = "a" }, null);
    defer gpa.free(res);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":\"a\",\"result\":null}", res);
    const err = try jsonrpc.errorResponse(gpa, .{ .number = 7 }, jsonrpc.method_not_found, "no");
    defer gpa.free(err);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"no\"}}", err);
}

test "jsonrpc: messages read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const req = try jsonrpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":\"s1\",\"method\":\"workspace/configuration\",\"params\":{\"items\":[]}}");
    try testing.expect(req == .request);
    try testing.expect(req.request.id.eql(.{ .string = "s1" }));
    try testing.expectEqualStrings("workspace/configuration", req.request.method);
    const note = try jsonrpc.parse(a, "{\"jsonrpc\":\"2.0\",\"method\":\"window/logMessage\"}");
    try testing.expect(note == .notification and note.notification.params == null);
    const res = try jsonrpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":null}");
    try testing.expect(res == .response and res.response.err == null);
    try testing.expect((res.response.id orelse return error.TestExpectedId).eql(.{ .number = 3 }));
    const bad = try jsonrpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"parse\"}}");
    try testing.expect(bad.response.id == null);
    try testing.expectEqual(@as(i64, -32700), (bad.response.err orelse return error.TestExpectedError).code);
    try testing.expectError(error.NotJson, jsonrpc.parse(a, "{"));
    try testing.expectError(error.NotAMessage, jsonrpc.parse(a, "[1]"));
    try testing.expectError(error.NotAMessage, jsonrpc.parse(a, "{\"id\":1}"));
}
