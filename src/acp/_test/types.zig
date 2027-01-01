//! Tests: the types read from the specification's examples
//! (agentclientprotocol.com, "Prompt Turn", "Tool Calls", "Agent Plan",
//! "Initialization"; schema 1.39.1).

const std = @import("std");
const jsonrpc = @import("../../jsonrpc/__root__.zig");
const types = @import("../types.zig");

const testing = std.testing;

fn parse(arena: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
}

test "acp types: message chunks, unknown kinds passed over" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const u = try types.update(arena, try parse(arena,
        \\{"sessionUpdate":"agent_message_chunk","messageId":"msg_agent_c42b9","content":{"type":"text","text":"I'll analyze your code..."}}
    ));
    try testing.expectEqualStrings("I'll analyze your code...", u.agent_message.content.text);
    try testing.expectEqualStrings("msg_agent_c42b9", u.agent_message.message_id orelse return error.Missing);
    const usage = try types.update(arena, try parse(arena,
        \\{"sessionUpdate":"compaction_update","used":53000,"size":200000}
    ));
    try testing.expectEqualStrings("compaction_update", usage.other);
    const img = try types.update(arena, try parse(arena,
        \\{"sessionUpdate":"user_message_chunk","content":{"type":"image","data":"AA==","mimeType":"image/png"}}
    ));
    try testing.expect(img.user_message.content == .image);
    try testing.expectError(error.BadParams, types.update(arena, try parse(arena,
        \\{"sessionUpdate":"agent_thought_chunk"}
    )));
}

test "acp types: tool calls, diffs and locations" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const call = try types.update(arena, try parse(arena,
        \\{"sessionUpdate":"tool_call","toolCallId":"call_001","title":"Reading configuration file","kind":"read","status":"pending",
        \\ "locations":[{"path":"/home/user/project/src/main.py","line":42},{"path":"/a"}]}
    ));
    const t = call.tool_call;
    try testing.expectEqualStrings("call_001", t.id);
    try testing.expectEqual(types.ToolKind.read, t.kind orelse return error.Missing);
    try testing.expectEqual(types.ToolStatus.pending, t.status orelse return error.Missing);
    const locs = t.locations orelse return error.Missing;
    try testing.expectEqual(@as(?u32, 42), locs[0].line);
    try testing.expectEqual(@as(?u32, null), locs[1].line);
    try testing.expect(t.content == null);

    const upd = try types.update(arena, try parse(arena,
        \\{"sessionUpdate":"tool_call_update","toolCallId":"call_001","status":"completed","kind":"teleport",
        \\ "content":[{"type":"content","content":{"type":"text","text":"Found 3 configuration files..."}},
        \\  {"type":"diff","path":"/home/user/project/src/config.json","oldText":"{\n  \"debug\": false\n}","newText":"{\n  \"debug\": true\n}"},
        \\  {"type":"diff","path":"/new.txt","oldText":null,"newText":"x"},
        \\  {"type":"terminal","terminalId":"term_xyz789"}]}
    ));
    const u = upd.tool_call_update;
    // a kind not known is the default
    try testing.expectEqual(types.ToolKind.other, u.kind orelse return error.Missing);
    try testing.expect(u.title == null);
    const c = u.content orelse return error.Missing;
    try testing.expectEqualStrings("Found 3 configuration files...", c[0].content.text);
    try testing.expectEqualStrings("{\n  \"debug\": true\n}", c[1].diff.new_text);
    try testing.expect(c[1].diff.old_text != null);
    try testing.expect(c[2].diff.old_text == null);
    try testing.expectEqualStrings("term_xyz789", c[3].terminal);
}

test "acp types: plans, permission options, the agent" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const p = try types.update(arena, try parse(arena,
        \\{"sessionUpdate":"plan","entries":[{"content":"Check for syntax errors","priority":"high","status":"pending"},
        \\ {"content":"Identify potential type issues","priority":"medium","status":"in_progress"}]}
    ));
    try testing.expectEqual(@as(usize, 2), p.plan.content.items.len);
    try testing.expectEqual(types.Priority.high, p.plan.content.items[0].priority);
    try testing.expectEqual(types.PlanStatus.in_progress, p.plan.content.items[1].status);

    const opts = try types.options(arena, try parse(arena,
        \\[{"optionId":"allow-once","name":"Allow once","kind":"allow_once"},{"optionId":"reject-once","name":"Reject","kind":"reject_once"},{"optionId":"x","name":"X","kind":"maybe"}]
    ));
    try testing.expectEqual(types.PermissionKind.reject_once, opts[1].kind);
    try testing.expectEqual(types.PermissionKind.other, opts[2].kind);

    const a = try types.agent(arena, try parse(arena,
        \\{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"audio":true,"embeddedContext":true},"mcpCapabilities":{"http":true,"sse":true}},
        \\ "agentInfo":{"name":"agent-name","title":"Agent Name","version":"1.0.0"},
        \\ "authMethods":[{"id":"login","name":"Log in"},{"id":"cli","name":"Log in in a terminal","type":"terminal","args":["--login"]}]}
    ));
    try testing.expectEqual(@as(i64, 1), a.version);
    try testing.expect(a.load_session and a.image and a.embedded_context and a.mcp_http);
    try testing.expectEqualStrings("Agent Name", a.title);
    try testing.expectEqual(types.AuthKind.agent, a.auth_methods[0].kind);
    try testing.expectEqual(types.AuthKind.terminal, a.auth_methods[1].kind);
    try testing.expectEqualStrings("--login", a.auth_methods[1].args[0]);
    // the least an agent may answer
    const least = try types.agent(arena, try parse(arena, "{\"protocolVersion\":1}"));
    try testing.expect(!least.load_session);
    try testing.expectEqual(@as(usize, 0), least.auth_methods.len);
}

test "acp types: prompt blocks and servers as written" {
    const gpa = testing.allocator;
    const blocks = [_]types.PromptBlock{ .{ .text = "Hi" }, .{ .resource_link = .{ .uri = "file:///a.zig", .name = "a.zig" } } };
    const text = try std.json.Stringify.valueAlloc(gpa, blocks, .{});
    defer gpa.free(text);
    try testing.expectEqualStrings("[{\"type\":\"text\",\"text\":\"Hi\"},{\"type\":\"resource_link\",\"uri\":\"file:///a.zig\",\"name\":\"a.zig\"}]", text);
    const server: types.McpServer = .{ .name = "riptide", .command = "C:\\r.exe", .args = &.{"mcp"}, .env = &.{.{ .name = "A", .value = "1" }} };
    const s = try std.json.Stringify.valueAlloc(gpa, server, .{});
    defer gpa.free(s);
    try testing.expectEqualStrings("{\"name\":\"riptide\",\"command\":\"C:\\\\r.exe\",\"args\":[\"mcp\"],\"env\":[{\"name\":\"A\",\"value\":\"1\"}]}", s);
}

test "acp types: a command's output kept from its end, by whole characters" {
    // six bytes, the second character two of them
    const cut = types.keepEnd("h\u{e9}llo", 4);
    try testing.expectEqualStrings("llo", cut.text);
    try testing.expect(cut.truncated);
    const fits = types.keepEnd("abc", 3);
    try testing.expectEqualStrings("abc", fits.text);
    try testing.expect(!fits.truncated);
    try testing.expect(!types.keepEnd("abc", null).truncated);
    try testing.expectEqualStrings("", types.keepEnd("abc", 0).text);
}

test "acp types: a prompt's image and embedded file" {
    const blocks = [_]types.PromptBlock{
        .{ .image = .{ .data = "\x89PNG", .mime = "image/png" } },
        .{ .resource = .{ .uri = "file:///C:/a.txt", .text = "a \"b\"\n", .mime = "text/plain" } },
    };
    const body = try jsonrpc.request(testing.allocator, .{ .number = 1 }, "x", &blocks);
    defer testing.allocator.free(body);
    try testing.expect(std.mem.find(u8, body, "{\"type\":\"image\",\"data\":\"iVBORw==\",\"mimeType\":\"image/png\"}") != null);
    try testing.expect(std.mem.find(u8, body, "{\"type\":\"resource\",\"resource\":{\"uri\":\"file:///C:/a.txt\",\"text\":\"a \\\"b\\\"\\n\",\"mimeType\":\"text/plain\"}}") != null);
}

test "acp types: a terminal login's arguments and variables" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const a = try types.agent(arena, try parse(arena,
        \\{"protocolVersion":1,"authMethods":[{"id":"t","name":"Log In","type":"terminal","args":["--setup"],"env":{"MODE":"login"}}]}
    ));
    const m = a.auth_methods[0];
    try testing.expectEqual(.terminal, m.kind);
    try testing.expectEqualStrings("--setup", m.args[0]);
    try testing.expectEqualDeep(types.EnvVariable{ .name = "MODE", .value = "login" }, m.env[0]);
}
