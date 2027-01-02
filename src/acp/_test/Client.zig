//! Tests: the client's requests and what the agent's messages mean.

const std = @import("std");
const rstd = @import("rstd");
const Client = rstd.acp.Client;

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
    try testing.expectEqualStrings("s1", (try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"sessionId\":\"s1\"}}")).session.id);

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
    const unknown = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"_vendor/ask\",\"params\":{\"sessionId\":\"s1\"}}");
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

test "acp client: the agent's terminals asked for and answered" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();

    const init = try parse(arena, try c.initialize(arena, .{ .name = "riptide", .title = "RIPTIDE", .version = "0.3.0" }, .{ .terminal = true }));
    try testing.expect((member(init, &.{ "params", "clientCapabilities", "terminal" }) orelse return error.Missing).bool);

    // the specification's example
    const made = try c.handle(arena,
        \\{"jsonrpc":"2.0","id":5,"method":"terminal/create","params":{"sessionId":"sess_abc123def456","command":"npm","args":["test","--coverage"],
        \\ "env":[{"name":"NODE_ENV","value":"test"}],"cwd":"/home/user/project","outputByteLimit":1048576}}
    );
    const t = made.create_terminal;
    try testing.expectEqualStrings("sess_abc123def456", t.session);
    try testing.expectEqualStrings("npm", t.command);
    try testing.expectEqualStrings("--coverage", t.args[1]);
    try testing.expectEqualStrings("NODE_ENV", t.env[0].name);
    try testing.expectEqualStrings("test", t.env[0].value);
    try testing.expectEqualStrings("/home/user/project", t.cwd orelse return error.Missing);
    try testing.expectEqual(@as(?u64, 1048576), t.output_limit);
    const id = try parse(arena, try Client.answerTerminalCreated(arena, t.id, "term_xyz789"));
    try testing.expectEqualStrings("term_xyz789", (member(id, &.{ "result", "terminalId" }) orelse return error.Missing).string);
    // the least it may ask
    const least = (try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"terminal/create\",\"params\":{\"sessionId\":\"s\",\"command\":\"ls\"}}")).create_terminal;
    try testing.expectEqual(@as(usize, 0), least.args.len);
    try testing.expect(least.cwd == null and least.output_limit == null);

    const methods = [_][]const u8{ "terminal/output", "terminal/wait_for_exit", "terminal/kill", "terminal/release" };
    const kinds = [_]Client.TerminalAsk{ .output, .wait_for_exit, .kill, .release };
    for (methods, kinds) |m, k| {
        const e = try c.handle(arena, try arena.print("{{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"{s}\",\"params\":{{\"sessionId\":\"s\",\"terminalId\":\"term_1\"}}}}", .{m}));
        try testing.expectEqual(k, e.terminal.asked);
        try testing.expectEqualStrings("term_1", e.terminal.terminal);
    }
    const out = try parse(arena, try Client.answerTerminalOutput(arena, .{ .number = 7 }, "Running tests...\n", false, .{ .code = 0 }));
    try testing.expectEqualStrings("Running tests...\n", (member(out, &.{ "result", "output" }) orelse return error.Missing).string);
    try testing.expectEqual(@as(i64, 0), (member(out, &.{ "result", "exitStatus", "exitCode" }) orelse return error.Missing).integer);
    // null members are left out
    try testing.expect(member(out, &.{ "result", "exitStatus", "signal" }) == null);
    const running = try parse(arena, try Client.answerTerminalOutput(arena, .{ .number = 7 }, "", true, null));
    try testing.expect((member(running, &.{ "result", "truncated" }) orelse return error.Missing).bool);
    try testing.expect(member(running, &.{ "result", "exitStatus" }) == null);
    const exit = try parse(arena, try Client.answerTerminalExit(arena, .{ .number = 7 }, .{ .signal = "SIGKILL" }));
    try testing.expect(member(exit, &.{ "result", "exitCode" }) == null);
    try testing.expectEqualStrings("SIGKILL", (member(exit, &.{ "result", "signal" }) orelse return error.Missing).string);
    try testing.expect((member(try parse(arena, try Client.answerDone(arena, .{ .number = 7 })), &.{"result"}) orelse return error.Missing) == .object);

    // no terminal named, or a limit that is no count
    const bad = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"terminal/output\",\"params\":{\"sessionId\":\"s\"}}");
    try testing.expectEqual(@as(i64, Client.invalid_params), (member(try parse(arena, bad.reply), &.{ "error", "code" }) orelse return error.Missing).integer);
    const limit = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"terminal/create\",\"params\":{\"sessionId\":\"s\",\"command\":\"ls\",\"outputByteLimit\":-1}}");
    try testing.expect(limit == .reply);
}

test "acp client: a session loaded and resumed" {
    const gpa = testing.allocator;
    var c: Client = .init(gpa);
    defer c.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    gpa.free(try c.initialize(gpa, .{ .name = "t", .title = "T", .version = "1" }, .{}));
    const started = try c.handle(a,
        \\{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"sessionCapabilities":{"resume":{}}}}}
    );
    try testing.expect(started.started.load_session and started.started.resume_session);
    const load = try c.loadSession(gpa, "s7", "C:\\p", &.{});
    defer gpa.free(load);
    try testing.expect(std.mem.find(u8, load, "\"method\":\"session/load\",\"params\":{\"sessionId\":\"s7\",\"cwd\":\"C:\\\\p\",\"mcpServers\":[]}") != null);
    // the answer names no session: it is the one asked for
    const got = try c.handle(a,
        \\{"jsonrpc":"2.0","id":2,"result":{}}
    );
    try testing.expectEqualStrings("s7", got.session.id);
    gpa.free(try c.resumeSession(gpa, "s8", "C:\\p", &.{}));
    const gone = try c.handle(a,
        \\{"jsonrpc":"2.0","id":3,"error":{"code":-32002,"message":"Unknown session"}}
    );
    try testing.expectEqual(.resume_session, gone.failed.asked);
    try testing.expectEqualStrings("s8", gone.failed.session);
}
