//! Tests: the client's requests and what the agent's messages mean.

const std = @import("std");
const Client = @import("../Client.zig");

const testing = std.testing;

fn parse(arena: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
}

fn member(v: std.json.Value, path: []const []const u8) ?std.json.Value {
    var at = v;
    for (path) |p| at = switch (at) {
        .object => |o| o.get(p) orelse return null,
        else => return null,
    };
    return at;
}

test "acp client: requests and their answers" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();

    const init = try c.initialize(arena, .{ .name = "riptide", .title = "RIPTIDE", .version = "0.3.0" }, .{ .read_files = true, .write_files = true });
    const iv = try parse(arena, init);
    try testing.expectEqual(@as(i64, 1), (member(iv, &.{ "params", "protocolVersion" }) orelse return error.Missing).integer);
    try testing.expect((member(iv, &.{ "params", "clientCapabilities", "fs", "writeTextFile" }) orelse return error.Missing).bool);
    try testing.expect(!(member(iv, &.{ "params", "clientCapabilities", "terminal" }) orelse return error.Missing).bool);
    try testing.expect(c.waits(.initialize));
    const started = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":1,\"agentInfo\":{\"name\":\"fake\",\"version\":\"1\"}}}");
    try testing.expectEqualStrings("fake", started.started.name);
    try testing.expect(!c.waits(.initialize));
    // an answer to nothing asked
    try testing.expect(try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}") == .none);

    const ns = try parse(arena, try c.newSession(arena, "C:\\p", &.{.{ .name = "riptide", .command = "C:\\r.exe", .args = &.{"mcp"} }}));
    try testing.expectEqualStrings("session/new", (member(ns, &.{"method"}) orelse return error.Missing).string);
    const server = (member(ns, &.{ "params", "mcpServers" }) orelse return error.Missing).array.items[0];
    try testing.expectEqualStrings("mcp", (member(server, &.{"args"}) orelse return error.Missing).array.items[0].string);
    // refused for want of a login
    const refused = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32000,\"message\":\"Authentication required\"}}");
    try testing.expectEqual(Client.Asked.new_session, refused.failed.asked);
    try testing.expectEqual(@as(i64, Client.auth_required), refused.failed.code);
    _ = try c.authenticate(arena, "login");
    try testing.expect(try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{}}") == .authenticated);
    _ = try c.newSession(arena, "C:\\p", &.{});
    try testing.expectEqualStrings("s1", (try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"sessionId\":\"s1\"}}")).session);

    _ = try c.prompt(arena, "s1", &.{.{ .text = "hello" }});
    const ended = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"stopReason\":\"cancelled\"}}");
    try testing.expectEqualStrings("s1", ended.turn_ended.session);
    try testing.expectEqual(.cancelled, ended.turn_ended.reason);
    const cancel = try parse(arena, try Client.cancel(arena, "s1"));
    try testing.expect(member(cancel, &.{"id"}) == null);
    try testing.expectEqualStrings("s1", (member(cancel, &.{ "params", "sessionId" }) orelse return error.Missing).string);
}

test "acp client: the agent's requests and notifications" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();

    const perm = try c.handle(arena,
        \\{"jsonrpc":"2.0","id":5,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"call_001"},
        \\ "options":[{"optionId":"allow-once","name":"Allow once","kind":"allow_once"},{"optionId":"reject-once","name":"Reject","kind":"reject_once"}]}}
    );
    try testing.expectEqualStrings("call_001", perm.permission.tool.id);
    try testing.expectEqual(@as(usize, 2), perm.permission.options.len);
    const yes = try parse(arena, try Client.answerPermission(arena, perm.permission.id, "allow-once"));
    try testing.expectEqualStrings("selected", (member(yes, &.{ "result", "outcome", "outcome" }) orelse return error.Missing).string);
    try testing.expectEqualStrings("allow-once", (member(yes, &.{ "result", "outcome", "optionId" }) orelse return error.Missing).string);
    const no = try parse(arena, try Client.answerPermission(arena, perm.permission.id, null));
    try testing.expectEqualStrings("cancelled", (member(no, &.{ "result", "outcome", "outcome" }) orelse return error.Missing).string);

    const read = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":\"r\",\"method\":\"fs/read_text_file\",\"params\":{\"sessionId\":\"s1\",\"path\":\"/p/main.py\",\"line\":10,\"limit\":50}}");
    try testing.expectEqualStrings("r", read.read_file.id.string);
    try testing.expectEqual(@as(?u32, 10), read.read_file.line);
    try testing.expectEqual(@as(?u32, 50), read.read_file.limit);
    const write = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"fs/write_text_file\",\"params\":{\"sessionId\":\"s1\",\"path\":\"/p/c.json\",\"content\":\"{}\"}}");
    try testing.expectEqualStrings("{}", write.write_file.content);
    const done = try parse(arena, try Client.answerWrite(arena, write.write_file.id));
    try testing.expect((member(done, &.{"result"}) orelse return error.Missing) == .object);

    // what the client does not take is answered here
    const unknown = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"terminal/create\",\"params\":{\"sessionId\":\"s1\",\"command\":\"ls\"}}");
    try testing.expectEqual(@as(i64, -32601), (member(try parse(arena, unknown.reply), &.{ "error", "code" }) orelse return error.Missing).integer);
    const bad = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"fs/read_text_file\",\"params\":{\"sessionId\":\"s1\",\"line\":-1}}");
    try testing.expectEqual(@as(i64, Client.invalid_params), (member(try parse(arena, bad.reply), &.{ "error", "code" }) orelse return error.Missing).integer);

    const upd = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"Hi\"}}}}");
    try testing.expectEqualStrings("Hi", upd.update.update.agent_message.content.text);
    // what cannot be read wants no answer
    try testing.expect(try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{}}}") == .none);
    try testing.expect(try c.handle(arena, "not json") == .none);
    try testing.expect(try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"_vendor/thing\"}") == .none);
}
