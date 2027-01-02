const std = @import("std");
const rstd = @import("rstd");
const Server = rstd.mcp.Server;

const testing = std.testing;

const tools = [_]Server.Tool{
    .{ .name = "get_selection", .description = "The selection." },
    .{ .name = "evaluate", .description = "An expression's value.", .input_schema = "{\"type\":\"object\",\"properties\":{\"expression\":{\"type\":\"string\"}},\"required\":[\"expression\"]}" },
};

fn server() Server {
    return .{ .info = .{ .name = "test", .version = "1.0.0" }, .tools = &tools };
}

/// The answer's JSON, parsed in `arena`.
fn reply(arena: std.mem.Allocator, s: *Server, body: []const u8) !std.json.Value {
    const out = try s.handle(arena, body);
    try testing.expect(out == .reply);
    return std.json.parseFromSliceLeaky(std.json.Value, arena, out.reply, .{});
}

fn get(v: std.json.Value, path: []const []const u8) ?std.json.Value {
    var at: ?std.json.Value = v;
    for (path) |p| at = Server.field(at, p);
    return at;
}

test "mcp server: a legacy client's handshake, list and call" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s = server();
    const init = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"c\",\"version\":\"1\"}}}");
    try testing.expectEqualStrings("2025-06-18", (get(init, &.{ "result", "protocolVersion" }) orelse return error.Missing).string);
    try testing.expectEqualStrings("test", (get(init, &.{ "result", "serverInfo", "name" }) orelse return error.Missing).string);
    try testing.expect((get(init, &.{ "result", "capabilities", "tools" }) orelse return error.Missing) == .object);
    try testing.expectEqual(@as(?usize, 1), s.legacy);
    // a version not known agrees the newest legacy one
    var t = server();
    const other = try reply(arena, &t, "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2099-01-01\"}}");
    try testing.expectEqualStrings("2025-11-25", (get(other, &.{ "result", "protocolVersion" }) orelse return error.Missing).string);

    try testing.expect(try s.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}") == .none);
    const listed = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
    const list = (get(listed, &.{ "result", "tools" }) orelse return error.Missing).array.items;
    try testing.expectEqual(@as(usize, 2), list.len);
    try testing.expectEqualStrings("evaluate", (get(list[1], &.{"name"}) orelse return error.Missing).string);
    try testing.expectEqualStrings("string", (get(list[1], &.{ "inputSchema", "properties", "expression", "type" }) orelse return error.Missing).string);
    try testing.expect((get(list[0], &.{ "annotations", "readOnlyHint" }) orelse return error.Missing).bool);

    const out = try s.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":\"c1\",\"method\":\"tools/call\",\"params\":{\"name\":\"evaluate\",\"arguments\":{\"expression\":\"x\"}}}");
    try testing.expect(out == .call);
    try testing.expectEqualStrings("evaluate", out.call.name);
    try testing.expectEqualStrings("c1", out.call.id.string);
    try testing.expectEqualStrings("x", (get(out.call.arguments orelse return error.Missing, &.{"expression"}) orelse return error.Missing).string);
    const answered = try Server.toolResult(arena, out.call.id, "{\"value\":1}", false);
    const a = try std.json.parseFromSliceLeaky(std.json.Value, arena, answered, .{});
    const content = (get(a, &.{ "result", "content" }) orelse return error.Missing).array.items;
    try testing.expectEqualStrings("{\"value\":1}", (get(content[0], &.{"text"}) orelse return error.Missing).string);
    try testing.expect(!(get(a, &.{ "result", "isError" }) orelse return error.Missing).bool);

    // two texts, in order
    const two = try std.json.parseFromSliceLeaky(std.json.Value, arena, try Server.toolResultTexts(arena, out.call.id, &.{ "FILE_SAVED", "text\n" }, false), .{});
    const items = (get(two, &.{ "result", "content" }) orelse return error.Missing).array.items;
    try testing.expectEqual(@as(usize, 2), items.len);
    try testing.expectEqualStrings("FILE_SAVED", (get(items[0], &.{"text"}) orelse return error.Missing).string);
    try testing.expectEqualStrings("text\n", (get(items[1], &.{"text"}) orelse return error.Missing).string);
}

test "mcp server: a modern client's discovery, its version checked" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s = server();
    const found = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":\"d\",\"method\":\"server/discover\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientInfo\":{\"name\":\"c\",\"version\":\"1\"},\"io.modelcontextprotocol/clientCapabilities\":{}}}}");
    const versions = (get(found, &.{ "result", "supportedVersions" }) orelse return error.Missing).array.items;
    try testing.expectEqualStrings("2026-07-28", versions[0].string);
    try testing.expectEqualStrings("complete", (get(found, &.{ "result", "resultType" }) orelse return error.Missing).string);
    try testing.expectEqualStrings("test", (get(found, &.{ "result", "_meta", "io.modelcontextprotocol/serverInfo", "name" }) orelse return error.Missing).string);
    try testing.expect((get(found, &.{ "result", "capabilities", "tools" }) orelse return error.Missing) == .object);
    try testing.expect(s.legacy == null);

    const refused = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2027-01-01\"}}}");
    try testing.expectEqual(@as(i64, Server.unsupported_version), (get(refused, &.{ "error", "code" }) orelse return error.Missing).integer);
    try testing.expectEqualStrings("2027-01-01", (get(refused, &.{ "error", "data", "requested" }) orelse return error.Missing).string);
    try testing.expectEqual(@as(i64, 2), (get(refused, &.{"id"}) orelse return error.Missing).integer);

    const listed = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"}}}");
    try testing.expectEqualStrings("complete", (get(listed, &.{ "result", "resultType" }) orelse return error.Missing).string);
}

test "mcp server: errors, ping and cancellation" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s = server();
    const unknown = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"nothing\"}}");
    try testing.expectEqual(@as(i64, Server.invalid_params), (get(unknown, &.{ "error", "code" }) orelse return error.Missing).integer);
    const no_method = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"prompts/list\"}");
    try testing.expectEqual(@as(i64, -32601), (get(no_method, &.{ "error", "code" }) orelse return error.Missing).integer);
    const not_json = try reply(arena, &s, "{nope");
    try testing.expect((get(not_json, &.{"id"}) orelse return error.Missing) == .null);
    try testing.expectEqual(@as(i64, -32700), (get(not_json, &.{ "error", "code" }) orelse return error.Missing).integer);
    const pong = try reply(arena, &s, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"ping\"}");
    try testing.expect(get(pong, &.{"result"}) != null);
    const c = try s.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":7,\"reason\":\"no\"}}");
    try testing.expect(c == .canceled);
    try testing.expectEqual(@as(i64, 7), c.canceled.number);
}
