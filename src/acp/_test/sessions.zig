//! Tests: an agent's sessions listed by pages, and the times it gives.

const std = @import("std");
const rstd = @import("rstd");
const Client = rstd.acp.Client;
const sessions = rstd.acp.sessions;

const testing = std.testing;

test "acp sessions: the capability, the request, its pages, and an answer that cannot be read" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();
    _ = try c.initialize(a, .{ .name = "riptide", .title = "RIPTIDE", .version = "0" }, .{});
    const started = try c.handle(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":1,\"agentCapabilities\":{\"sessionCapabilities\":{\"list\":{}}}}}");
    try testing.expect(started.started.list_sessions and !started.started.resume_session);

    const first = try c.listSessions(a, "C:\\p", null);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/list\",\"params\":{\"cwd\":\"C:\\\\p\"}}", first);
    const one = (try c.handle(a,
        \\{"jsonrpc":"2.0","id":2,"result":{"sessions":[
        \\ {"sessionId":"s1","cwd":"C:\\p","title":"Fix it","updatedAt":"2026-12-25T18:04:05Z"},
        \\ {"sessionId":"s2","cwd":"C:\\p","title":null,"updatedAt":"yesterday"}],"nextCursor":"n"}}
    )).sessions;
    try testing.expectEqual(2, one.sessions.len);
    try testing.expectEqualStrings("Fix it", one.sessions[0].title);
    try testing.expectEqual(1798221845, one.sessions[0].updated);
    try testing.expectEqualStrings("", one.sessions[1].title);
    try testing.expectEqual(null, one.sessions[1].updated);
    const second = try c.listSessions(a, "C:\\p", one.next);
    try testing.expect(std.mem.endsWith(u8, second, "\"cursor\":\"n\"}}"));
    const last = (try c.handle(a, "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"sessions\":[]}}")).sessions;
    try testing.expectEqual(0, last.sessions.len);
    try testing.expectEqual(null, last.next);

    _ = try c.listSessions(a, "C:\\p", null);
    const bad = try c.handle(a, "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"sessions\":[{\"title\":\"no ID\"}]}}");
    try testing.expectEqual(Client.Asked.list_sessions, bad.failed.asked);
}

test "acp sessions: a time as ISO 8601 writes it" {
    try testing.expectEqual(0, sessions.timestamp("1970-01-01T00:00:00Z"));
    try testing.expectEqual(951782400, sessions.timestamp("2000-02-29T00:00:00Z"));
    try testing.expectEqual(951868800, sessions.timestamp("2000-03-01T00:00:00.000Z"));
    try testing.expectEqual(1798221845, sessions.timestamp("2026-12-25T18:04:05.123456Z"));
    try testing.expectEqual(1798221845, sessions.timestamp("2026-12-25T19:34:05+01:30"));
    try testing.expectEqual(1798221845, sessions.timestamp("2026-12-25T12:04:05-06:00"));
    for ([_][]const u8{ "", "2026-12-25", "2026-12-25T18:04:05", "2026-13-25T18:04:05Z", "2026-12-25T18:04:05.Z", "2026-12-25T18:04:05.5", "2026-12-25T18:04:05+0100", "2026-12-2xT18:04:05Z" }) |t| try testing.expectEqual(null, sessions.timestamp(t));
}
