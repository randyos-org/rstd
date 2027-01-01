//! The client's side of one connection to an agent of the Agent Client
//! Protocol (version 1; agentclientprotocol.com, schema 1.39.1): the
//! bodies of the requests it makes, with IDs of its own, and what each
//! message of the agent's means, as an event. The messages are
//! `jsonrpc`'s, a body a line on the agent's standard streams
//! (`mcp.Lines` frames them); the process and the transport are the
//! caller's. Requests the agent makes come out as events, answered by the
//! caller with this file's answer bodies; one the client does not know,
//! or whose parameters it cannot read, is answered here, as a reply.

const std = @import("std");
const jsonrpc = @import("../jsonrpc/__root__.zig");
const types = @import("types.zig");
const options = @import("options.zig");
const sessions = @import("sessions.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Id = jsonrpc.Id;
const Client = @This();

/// ACP's error codes beside JSON-RPC's.
pub const auth_required = -32000;
pub const resource_not_found = -32002;
pub const request_cancelled = -32800;
pub const invalid_params = -32602;

/// What a request of the client's asked.
pub const Asked = enum { initialize, authenticate, new_session, load_session, resume_session, list_sessions, prompt, set_option, set_mode };

/// `mode` the mode asked for by `session/set_mode`, whose answer does not
/// say it.
const Pending = struct { id: i64, asked: Asked, session: []u8, mode: []u8 = "" };

/// Who the client is (`clientInfo`).
pub const Info = struct { name: []const u8, title: []const u8, version: []const u8 };

/// What a `terminal/*` request asks of a terminal the agent made.
pub const TerminalAsk = enum { output, wait_for_exit, kill, release };

/// How a terminal's command ended (`TerminalExitStatus`): its exit code,
/// or the signal that ended it.
pub const Exit = struct { code: ?u32 = null, signal: ?[]const u8 = null };

/// What the client offers the agent.
pub const Capabilities = struct {
    read_files: bool = false,
    write_files: bool = false,
    terminal: bool = false,
    /// Options that are on or off, beside the selects every client takes.
    boolean_options: bool = false,
    /// Plans by their IDs, as entries or Markdown.
    plans: bool = false,
    notices: bool = false,
    /// Logins the user makes in a terminal, by the agent's command line
    /// with the method's arguments and variables.
    terminal_login: bool = false,
};

/// What a message of the agent's means; its strings in the arena given to
/// `handle`.
pub const Event = union(enum) {
    /// Nothing for the caller: a notification passed over, or an answer
    /// to no request of this client's.
    none,
    /// A message to write back as it is.
    reply: []u8,
    /// The answer to `initialize`.
    started: types.Agent,
    authenticated,
    /// A session made or taken up again, by its ID, with its options and modes.
    session: struct { id: []const u8, state: options.State },
    /// A page of the sessions the agent has.
    sessions: sessions.Page,
    /// An option set: all the options as they are now.
    options: struct { session: []const u8, options: []const options.Option },
    /// The mode set.
    mode: struct { session: []const u8, mode: []const u8 },
    /// A turn of `session` ended.
    turn_ended: struct { session: []const u8, reason: types.StopReason },
    /// A request failed; `session` is the turn's for a prompt's.
    failed: struct { asked: Asked, session: []const u8, code: i64, message: []const u8 },
    update: struct { session: []const u8, update: types.Update },
    permission: struct { id: Id, session: []const u8, tool: types.ToolUpdate, options: []const types.PermissionOption },
    /// `line` and `limit` as asked; null for the file's start and end.
    read_file: struct { id: Id, session: []const u8, path: []const u8, line: ?u32, limit: ?u32 },
    write_file: struct { id: Id, session: []const u8, path: []const u8, content: []const u8 },
    /// `terminal/create`: a command to run, `cwd` absolute or null for the
    /// session's, keeping at most `output_limit` bytes of its output.
    create_terminal: struct {
        id: Id,
        session: []const u8,
        command: []const u8,
        args: []const []const u8,
        env: []const types.EnvVariable,
        cwd: ?[]const u8,
        output_limit: ?u64,
    },
    /// Another `terminal/*` request, about the terminal `terminal`.
    terminal: struct { id: Id, session: []const u8, terminal: []const u8, asked: TerminalAsk },
};

gpa: Allocator,
next_id: i64 = 1,
pending: std.ArrayList(Pending) = .empty,

pub fn init(gpa: Allocator) Client {
    return .{ .gpa = gpa };
}

pub fn deinit(self: *Client) void {
    for (self.pending.items) |p| self.freePending(p);
    self.pending.deinit(self.gpa);
}

fn freePending(self: *Client, p: Pending) void {
    self.gpa.free(p.session);
    self.gpa.free(p.mode);
}

/// Whether a request of `asked` waits for its answer.
pub fn waits(self: *const Client, asked: Asked) bool {
    for (self.pending.items) |p| if (p.asked == asked) return true;
    return false;
}

fn ask(self: *Client, gpa: Allocator, asked: Asked, session: []const u8, method: []const u8, params: anytype) Allocator.Error![]u8 {
    const id = self.next_id;
    const body = try jsonrpc.request(gpa, .{ .number = id }, method, params);
    errdefer gpa.free(body);
    const s = try self.gpa.dupe(u8, session);
    errdefer self.gpa.free(s);
    try self.pending.append(self.gpa, .{ .id = id, .asked = asked, .session = s });
    self.next_id += 1;
    return body;
}

/// `initialize`'s body, in `gpa`.
pub fn initialize(self: *Client, gpa: Allocator, info: Info, caps: Capabilities) Allocator.Error![]u8 {
    return self.ask(gpa, .initialize, "", "initialize", .{
        .protocolVersion = types.protocol_version,
        .clientCapabilities = .{
            .fs = .{ .readTextFile = caps.read_files, .writeTextFile = caps.write_files },
            .terminal = caps.terminal,
            .auth = if (caps.terminal_login) @as(?TerminalLogin, .{}) else null,
            .plan = if (caps.plans) @as(?Offered, jsonrpc.empty) else null,
            .session = .{
                .configOptions = if (caps.boolean_options) @as(?BooleanOptions, .{}) else null,
                .notices = if (caps.notices) @as(?Offered, jsonrpc.empty) else null,
            },
        },
        .clientInfo = info,
    });
}

const Offered = @TypeOf(jsonrpc.empty);
const TerminalLogin = struct { terminal: bool = true };
const BooleanOptions = struct { boolean: Offered = jsonrpc.empty };

/// `authenticate`'s body with the method `method_id`, in `gpa`.
pub fn authenticate(self: *Client, gpa: Allocator, method_id: []const u8) Allocator.Error![]u8 {
    return self.ask(gpa, .authenticate, "", "authenticate", .{ .methodId = method_id });
}

/// `session/new`'s body for the folder `cwd`, which is absolute, with
/// `servers`, in `gpa`.
pub fn newSession(self: *Client, gpa: Allocator, cwd: []const u8, servers: []const types.McpServer) Allocator.Error![]u8 {
    return self.ask(gpa, .new_session, "", "session/new", .{ .cwd = cwd, .mcpServers = servers });
}

/// `session/load`'s body, in `gpa`: the session `id` taken up again, its
/// conversation coming as updates before the answer. Only where the agent
/// offers `load_session`; `cwd` is the folder it was made with.
pub fn loadSession(self: *Client, gpa: Allocator, id: []const u8, cwd: []const u8, servers: []const types.McpServer) Allocator.Error![]u8 {
    return self.ask(gpa, .load_session, id, "session/load", .{ .sessionId = id, .cwd = cwd, .mcpServers = servers });
}

/// `session/resume`'s body, in `gpa`: as `loadSession` without the
/// conversation. Only where the agent offers `resume_session`.
pub fn resumeSession(self: *Client, gpa: Allocator, id: []const u8, cwd: []const u8, servers: []const types.McpServer) Allocator.Error![]u8 {
    return self.ask(gpa, .resume_session, id, "session/resume", .{ .sessionId = id, .cwd = cwd, .mcpServers = servers });
}

/// `session/list`'s body, in `gpa`: the agent's sessions in the folder
/// `cwd`, which is absolute, or in all for null; the first page, or the one
/// `cursor`, an earlier page's `next`, asks for. Only where the agent
/// offers `list_sessions`.
pub fn listSessions(self: *Client, gpa: Allocator, cwd: ?[]const u8, cursor: ?[]const u8) Allocator.Error![]u8 {
    return self.ask(gpa, .list_sessions, "", "session/list", .{ .cwd = cwd, .cursor = cursor });
}

/// `session/prompt`'s body for `session`, in `gpa`.
pub fn prompt(self: *Client, gpa: Allocator, session: []const u8, blocks: []const types.PromptBlock) Allocator.Error![]u8 {
    return self.ask(gpa, .prompt, session, "session/prompt", .{ .sessionId = session, .prompt = blocks });
}

/// `session/set_config_option`'s body, in `gpa`: the option `id` set to a
/// choice's value, or on or off.
pub fn setOption(self: *Client, gpa: Allocator, session: []const u8, id: []const u8, value: union(enum) { select: []const u8, boolean: bool }) Allocator.Error![]u8 {
    return switch (value) {
        .select => |v| self.ask(gpa, .set_option, session, "session/set_config_option", .{ .sessionId = session, .configId = id, .value = v }),
        .boolean => |v| self.ask(gpa, .set_option, session, "session/set_config_option", .{ .sessionId = session, .configId = id, .type = "boolean", .value = v }),
    };
}

/// `session/set_mode`'s body, in `gpa`.
pub fn setMode(self: *Client, gpa: Allocator, session: []const u8, mode: []const u8) Allocator.Error![]u8 {
    const copy = try self.gpa.dupe(u8, mode);
    errdefer self.gpa.free(copy);
    const body = try self.ask(gpa, .set_mode, session, "session/set_mode", .{ .sessionId = session, .modeId = mode });
    self.pending.items[self.pending.items.len - 1].mode = copy;
    return body;
}

/// `session/cancel`'s body for `session`, in `gpa`.
pub fn cancel(gpa: Allocator, session: []const u8) Allocator.Error![]u8 {
    return jsonrpc.notification(gpa, "session/cancel", .{ .sessionId = session });
}

/// The answer to permission request `id`: the option `option`, or
/// `cancelled` for null; in `gpa`.
pub fn answerPermission(gpa: Allocator, id: Id, option: ?[]const u8) Allocator.Error![]u8 {
    if (option) |o| return jsonrpc.response(gpa, id, .{ .outcome = .{ .outcome = "selected", .optionId = o } });
    return jsonrpc.response(gpa, id, .{ .outcome = .{ .outcome = "cancelled" } });
}

/// The answer to `fs/read_text_file` request `id`: the text, in `gpa`.
pub fn answerRead(gpa: Allocator, id: Id, text: []const u8) Allocator.Error![]u8 {
    return jsonrpc.response(gpa, id, .{ .content = text });
}

/// The answer to `fs/write_text_file` request `id`: done, in `gpa`.
pub fn answerWrite(gpa: Allocator, id: Id) Allocator.Error![]u8 {
    return answerDone(gpa, id);
}

/// The empty answer to request `id`, as `terminal/kill` and
/// `terminal/release` take, in `gpa`.
pub fn answerDone(gpa: Allocator, id: Id) Allocator.Error![]u8 {
    return jsonrpc.response(gpa, id, jsonrpc.empty);
}

/// The answer to `terminal/create` request `id`: the terminal's ID, in
/// `gpa`.
pub fn answerTerminalCreated(gpa: Allocator, id: Id, terminal: []const u8) Allocator.Error![]u8 {
    return jsonrpc.response(gpa, id, .{ .terminalId = terminal });
}

/// The answer to `terminal/output` request `id`: the output kept, whether
/// some was dropped from its start, and how it ended if it has; in `gpa`.
pub fn answerTerminalOutput(gpa: Allocator, id: Id, output: []const u8, truncated: bool, exit: ?Exit) Allocator.Error![]u8 {
    const status = if (exit) |e| ExitJson{ .exitCode = e.code, .signal = e.signal } else null;
    return jsonrpc.response(gpa, id, .{ .output = output, .truncated = truncated, .exitStatus = status });
}

/// The answer to `terminal/wait_for_exit` request `id`, once the command
/// ended, in `gpa`.
pub fn answerTerminalExit(gpa: Allocator, id: Id, exit: Exit) Allocator.Error![]u8 {
    return jsonrpc.response(gpa, id, ExitJson{ .exitCode = exit.code, .signal = exit.signal });
}

const ExitJson = struct { exitCode: ?u32, signal: ?[]const u8 };

/// The answer to request `id`: it failed with `code` and `message`.
pub fn answerError(gpa: Allocator, id: Id, code: i64, message: []const u8) Allocator.Error![]u8 {
    return jsonrpc.errorResponse(gpa, id, code, message);
}

/// What the message `body` means, its strings in `arena`.
pub fn handle(self: *Client, arena: Allocator, body: []const u8) Allocator.Error!Event {
    const msg = jsonrpc.parse(arena, body) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotJson, error.NotAMessage => return .none,
    };
    return switch (msg) {
        .response => |r| self.answered(arena, r.id orelse return .none, r.result, r.err),
        .notification => |n| notified(arena, n.method, n.params),
        .request => |r| request(arena, r.id, r.method, r.params) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadParams => .{ .reply = try answerError(arena, r.id, invalid_params, "Invalid params") },
        },
    };
}

fn answered(self: *Client, arena: Allocator, id: Id, result: ?Value, err: ?jsonrpc.ResponseError) Allocator.Error!Event {
    const n = switch (id) {
        .number => |n| n,
        .string => return .none,
    };
    const p = for (self.pending.items, 0..) |p, i| {
        if (p.id == n) break self.pending.orderedRemove(i);
    } else return .none;
    defer self.freePending(p);
    const session = try arena.dupe(u8, p.session);
    if (err) |e| return .{ .failed = .{ .asked = p.asked, .session = session, .code = e.code, .message = e.message } };
    const res = result orelse Value.null;
    const bad: Event = .{ .failed = .{ .asked = p.asked, .session = session, .code = invalid_params, .message = "The agent's answer could not be read." } };
    return switch (p.asked) {
        .initialize => .{ .started = types.agent(arena, res) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadParams => return bad,
        } },
        .authenticate => .authenticated,
        .new_session => .{ .session = .{ .id = types.optString(res, "sessionId") orelse return bad, .state = try options.state(arena, res) } },
        .load_session, .resume_session => .{ .session = .{ .id = session, .state = try options.state(arena, res) } },
        .list_sessions => .{ .sessions = sessions.page(arena, res) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadParams => return bad,
        } },
        .set_option => .{ .options = .{ .session = session, .options = try options.read(arena, types.get(res, "configOptions")) } },
        .set_mode => .{ .mode = .{ .session = session, .mode = try arena.dupe(u8, p.mode) } },
        .prompt => .{ .turn_ended = .{ .session = session, .reason = types.enumOf(types.StopReason, res, "stopReason", .other) } },
    };
}

fn notified(arena: Allocator, method: []const u8, params: ?Value) Allocator.Error!Event {
    if (!std.mem.eql(u8, method, "session/update")) return .none;
    const session = types.optString(params, "sessionId") orelse return .none;
    const u = types.get(params, "update") orelse return .none;
    // an update that cannot be read is passed over, as the agent wants no answer
    const read = types.update(arena, u) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadParams => return .none,
    };
    return .{ .update = .{ .session = session, .update = read } };
}

const Method = enum {
    @"session/request_permission",
    @"fs/read_text_file",
    @"fs/write_text_file",
    @"terminal/create",
    @"terminal/output",
    @"terminal/wait_for_exit",
    @"terminal/kill",
    @"terminal/release",
};

fn request(arena: Allocator, id: Id, method: []const u8, params: ?Value) (Allocator.Error || types.ReadError)!Event {
    const m = std.meta.stringToEnum(Method, method) orelse
        return .{ .reply = try answerError(arena, id, jsonrpc.method_not_found, "Method not found") };
    const session = try types.reqString(params, "sessionId");
    return switch (m) {
        .@"session/request_permission" => .{ .permission = .{
            .id = id,
            .session = session,
            .tool = try types.toolUpdate(arena, types.get(params, "toolCall") orelse return error.BadParams),
            .options = try types.options(arena, types.get(params, "options") orelse return error.BadParams),
        } },
        .@"fs/read_text_file" => .{ .read_file = .{
            .id = id,
            .session = session,
            .path = try types.reqString(params, "path"),
            .line = try lineOf(params, "line"),
            .limit = try lineOf(params, "limit"),
        } },
        .@"fs/write_text_file" => .{ .write_file = .{
            .id = id,
            .session = session,
            .path = try types.reqString(params, "path"),
            .content = try types.reqString(params, "content"),
        } },
        .@"terminal/create" => .{ .create_terminal = .{
            .id = id,
            .session = session,
            .command = try types.reqString(params, "command"),
            .args = try types.strings(arena, types.get(params, "args")),
            .env = try types.envVariables(arena, types.get(params, "env")),
            .cwd = types.optString(params, "cwd"),
            .output_limit = try limitOf(params),
        } },
        .@"terminal/output" => try terminalAsk(params, id, session, .output),
        .@"terminal/wait_for_exit" => try terminalAsk(params, id, session, .wait_for_exit),
        .@"terminal/kill" => try terminalAsk(params, id, session, .kill),
        .@"terminal/release" => try terminalAsk(params, id, session, .release),
    };
}

fn terminalAsk(params: ?Value, id: Id, session: []const u8, asked: TerminalAsk) types.ReadError!Event {
    return .{ .terminal = .{ .id = id, .session = session, .terminal = try types.reqString(params, "terminalId"), .asked = asked } };
}

fn limitOf(params: ?Value) types.ReadError!?u64 {
    const v = types.get(params, "outputByteLimit") orelse return null;
    return switch (v) {
        .integer => |n| std.math.cast(u64, n) orelse error.BadParams,
        else => error.BadParams,
    };
}

fn lineOf(params: ?Value, name: []const u8) types.ReadError!?u32 {
    const v = types.get(params, name) orelse return null;
    return switch (v) {
        .integer => |n| std.math.cast(u32, n) orelse error.BadParams,
        else => error.BadParams,
    };
}

test {
    _ = @import("_test/Client.zig");
}
