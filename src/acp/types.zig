//! The Agent Client Protocol's types, as a client reads and writes them
//! (schema 1.39.1, protocol version 1): the enumerations, read so that a
//! value not known is taken as the schema's default (its
//! `x-deserialize-default-on-error`), never an error; what the agent's
//! messages give (content, tool calls, plans, permission options, the
//! start's answer); and what the client writes (prompt blocks, MCP
//! servers). Strings read point into the parsed message.

const std = @import("std");
const lsp_types = @import("../lsp/types.zig");
const config = @import("options.zig");
const updates = @import("updates.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// The protocol version this client speaks.
pub const protocol_version: i64 = 1;

pub const ReadError = lsp_types.ReadError;

pub const StopReason = enum { end_turn, max_tokens, max_turn_requests, refusal, cancelled, other };
pub const ToolKind = enum { read, edit, delete, move, search, execute, think, fetch, switch_mode, other };
pub const ToolStatus = enum { pending, in_progress, completed, failed };
pub const PermissionKind = enum { allow_once, allow_always, reject_once, reject_always, other };
pub const Priority = updates.Priority;
pub const PlanStatus = updates.PlanStatus;
/// An `agent` method logs in by `authenticate`; a `terminal` one by the
/// client running the agent's program with its `args`.
pub const AuthKind = enum { agent, terminal };

/// A content block, as much of it as a client shows.
pub const Content = union(enum) {
    text: []const u8,
    resource_link: struct { uri: []const u8, name: []const u8 },
    /// An embedded resource; its text where it is text.
    resource: struct { uri: []const u8, text: ?[]const u8 },
    image,
    audio,
    other,
};

/// A change of a file: `old_text` null for a new one.
pub const Diff = struct { path: []const u8, old_text: ?[]const u8, new_text: []const u8 };

pub const ToolContent = union(enum) {
    content: Content,
    diff: Diff,
    /// A terminal of `terminal/create`, by its ID.
    terminal: []const u8,
    other,
};

/// A file a tool call reads or changes; `line` 1-based.
pub const Location = struct { path: []const u8, line: ?u32 = null };

/// A tool call as a `tool_call` or a `tool_call_update` gives it: what an
/// update leaves out is null.
pub const ToolUpdate = struct {
    id: []const u8,
    title: ?[]const u8 = null,
    kind: ?ToolKind = null,
    status: ?ToolStatus = null,
    content: ?[]const ToolContent = null,
    locations: ?[]const Location = null,
};

pub const PlanEntry = updates.PlanEntry;

pub const PermissionOption = struct { id: []const u8, name: []const u8, kind: PermissionKind };

pub const AuthMethod = struct {
    id: []const u8,
    name: []const u8,
    description: []const u8 = "",
    kind: AuthKind = .agent,
    /// A terminal method's arguments after the agent's command line.
    args: []const []const u8 = &.{},
    /// And the variables it adds.
    env: []const EnvVariable = &.{},
};

/// A chunk of a message; chunks of one `message_id` are one message.
pub const Chunk = struct { content: Content, message_id: ?[]const u8 = null };

/// What a `session/update` says.
pub const Update = union(enum) {
    user_message: Chunk,
    agent_message: Chunk,
    agent_thought: Chunk,
    tool_call: ToolUpdate,
    tool_call_update: ToolUpdate,
    /// A plan, whole, which replaces the one of its ID.
    plan: updates.Plan,
    /// The plan of this ID is no more.
    plan_removed: []const u8,
    /// The agent's commands, which replace those before.
    commands: []const updates.Command,
    /// The session's title; empty for none.
    title: []const u8,
    usage: updates.Usage,
    notice: updates.Notice,
    /// The session's options, which replace those before.
    options: []const config.Option,
    /// The mode the session is in now.
    mode: []const u8,
    /// An update of another kind, by its name, passed over.
    other: []const u8,
};

/// The agent, as `initialize` answers.
pub const Agent = struct {
    version: i64,
    name: []const u8 = "",
    title: []const u8 = "",
    agent_version: []const u8 = "",
    /// Whether a session may be taken up again: its conversation replayed
    /// (`session/load`), or not (`session/resume`).
    load_session: bool = false,
    resume_session: bool = false,
    /// Whether it lists its sessions (`session/list`).
    list_sessions: bool = false,
    image: bool = false,
    audio: bool = false,
    embedded_context: bool = false,
    mcp_http: bool = false,
    auth_methods: []const AuthMethod = &.{},
};

/// An environment variable of an MCP server.
pub const EnvVariable = struct { name: []const u8, value: []const u8 };

/// An MCP server the agent starts, on stdio; `command` absolute.
pub const McpServer = struct {
    name: []const u8,
    command: []const u8,
    args: []const []const u8 = &.{},
    env: []const EnvVariable = &.{},
};

/// Bytes written as a string in base64.
const Base64 = struct {
    bytes: []const u8,

    pub fn jsonStringify(self: Base64, jw: anytype) !void {
        try jw.beginWriteRaw();
        try jw.writer.writeByte('"');
        try std.base64.standard.Encoder.encodeWriter(jw.writer, self.bytes);
        try jw.writer.writeByte('"');
        jw.endWriteRaw();
    }
};

/// A block of a prompt: text, a link to a file by its URI, an image by its
/// file's bytes (only where the agent takes `image`), or a file's text
/// (only where it takes `embedded_context`).
pub const PromptBlock = union(enum) {
    text: []const u8,
    resource_link: struct { uri: []const u8, name: []const u8 },
    image: struct { data: []const u8, mime: []const u8, uri: ?[]const u8 = null },
    resource: struct { uri: []const u8, text: []const u8, mime: ?[]const u8 = null },

    pub fn jsonStringify(self: PromptBlock, jw: anytype) !void {
        switch (self) {
            .text => |t| try jw.write(.{ .type = "text", .text = t }),
            .resource_link => |l| try jw.write(.{ .type = "resource_link", .uri = l.uri, .name = l.name }),
            .image => |i| try jw.write(.{ .type = "image", .data = Base64{ .bytes = i.data }, .mimeType = i.mime, .uri = i.uri }),
            .resource => |r| try jw.write(.{ .type = "resource", .resource = .{ .uri = r.uri, .text = r.text, .mimeType = r.mime } }),
        }
    }
};

pub const get = lsp_types.get;
pub const optString = lsp_types.optString;
pub const reqString = lsp_types.reqString;
pub const enumOf = lsp_types.enumOf;

/// The variables of the object `v`, each a name and a string.
fn envMap(arena: Allocator, v: ?Value) Allocator.Error![]const EnvVariable {
    const map = switch (v orelse return &.{}) {
        .object => |o| o,
        else => return &.{},
    };
    var out: std.ArrayList(EnvVariable) = .empty;
    var it = map.iterator();
    while (it.next()) |e| switch (e.value_ptr.*) {
        .string => |s| try out.append(arena, .{ .name = e.key_ptr.*, .value = s }),
        else => {},
    };
    return out.items;
}

/// Whether `v` offers `name` by an object, which may be empty.
fn has(v: ?Value, name: []const u8) bool {
    const x = get(v, name) orelse return false;
    return x == .object;
}

fn optBool(v: ?Value, name: []const u8) bool {
    const b = get(v, name) orelse return false;
    return b == .bool and b.bool;
}

fn optLine(v: ?Value, name: []const u8) ?u32 {
    const n = get(v, name) orelse return null;
    return lsp_types.number(n) catch null;
}

fn optEnum(comptime E: type, v: ?Value, name: []const u8, default: E) ?E {
    if (get(v, name) == null) return null;
    return enumOf(E, v, name, default);
}

/// The strings of the array `v`, in `arena`; none where it is missing.
pub fn strings(arena: Allocator, v: ?Value) ReadError![]const []const u8 {
    const a = v orelse return &.{};
    const items = try lsp_types.array(a);
    const out = try arena.alloc([]const u8, items.len);
    for (items, out) |x, *o| o.* = try lsp_types.string(x);
    return out;
}

/// The environment variables of the array `v` (`EnvVariable`), in
/// `arena`; none where it is missing.
pub fn envVariables(arena: Allocator, v: ?Value) ReadError![]const EnvVariable {
    const a = v orelse return &.{};
    const items = try lsp_types.array(a);
    const out = try arena.alloc(EnvVariable, items.len);
    for (items, out) |x, *o| o.* = .{ .name = try reqString(x, "name"), .value = try reqString(x, "value") };
    return out;
}

/// The end of `text` that fits in `limit` bytes, cut at the start of a
/// UTF-8 character, as `terminal/output` keeps a command's output; and
/// whether anything was dropped.
pub fn keepEnd(text: []const u8, limit: ?u64) struct { text: []const u8, truncated: bool } {
    const l = limit orelse return .{ .text = text, .truncated = false };
    if (text.len <= l) return .{ .text = text, .truncated = false };
    var start = text.len - @as(usize, @intCast(l));
    // a continuation byte is not a character's start
    while (start < text.len and text[start] & 0xC0 == 0x80) start += 1;
    return .{ .text = text[start..], .truncated = true };
}

/// The content block `v`.
pub fn content(v: Value) ReadError!Content {
    const kind = try reqString(v, "type");
    if (std.mem.eql(u8, kind, "text")) return .{ .text = try reqString(v, "text") };
    if (std.mem.eql(u8, kind, "resource_link")) return .{ .resource_link = .{ .uri = try reqString(v, "uri"), .name = optString(v, "name") orelse "" } };
    if (std.mem.eql(u8, kind, "resource")) {
        const r = get(v, "resource") orelse return error.BadParams;
        return .{ .resource = .{ .uri = try reqString(r, "uri"), .text = optString(r, "text") } };
    }
    if (std.mem.eql(u8, kind, "image")) return .image;
    if (std.mem.eql(u8, kind, "audio")) return .audio;
    return .other;
}

fn toolContent(v: Value) ReadError!ToolContent {
    const kind = try reqString(v, "type");
    if (std.mem.eql(u8, kind, "content")) return .{ .content = try content(get(v, "content") orelse return error.BadParams) };
    if (std.mem.eql(u8, kind, "diff")) return .{ .diff = .{
        .path = try reqString(v, "path"),
        .old_text = optString(v, "oldText"),
        .new_text = try reqString(v, "newText"),
    } };
    if (std.mem.eql(u8, kind, "terminal")) return .{ .terminal = try reqString(v, "terminalId") };
    return .other;
}

/// The tool call or tool call update `v`, in `arena`.
pub fn toolUpdate(arena: Allocator, v: Value) ReadError!ToolUpdate {
    var out: ToolUpdate = .{
        .id = try reqString(v, "toolCallId"),
        .title = optString(v, "title"),
        .kind = optEnum(ToolKind, v, "kind", .other),
        .status = optEnum(ToolStatus, v, "status", .pending),
    };
    if (get(v, "content")) |c| {
        const items = try lsp_types.array(c);
        const list = try arena.alloc(ToolContent, items.len);
        for (items, list) |i, *o| o.* = try toolContent(i);
        out.content = list;
    }
    if (get(v, "locations")) |l| {
        const items = try lsp_types.array(l);
        const list = try arena.alloc(Location, items.len);
        for (items, list) |i, *o| o.* = .{ .path = try reqString(i, "path"), .line = optLine(i, "line") };
        out.locations = list;
    }
    return out;
}

/// The `update` of a `session/update`'s parameters, in `arena`.
pub fn update(arena: Allocator, v: Value) ReadError!Update {
    const kind = try reqString(v, "sessionUpdate");
    const Kind = enum { user_message_chunk, agent_message_chunk, agent_thought_chunk, tool_call, tool_call_update, plan, config_option_update, current_mode_update, plan_update, plan_removed, available_commands_update, session_info_update, usage_update, notice };
    const k = std.meta.stringToEnum(Kind, kind) orelse return .{ .other = kind };
    return switch (k) {
        .user_message_chunk => .{ .user_message = try chunk(v) },
        .agent_message_chunk => .{ .agent_message = try chunk(v) },
        .agent_thought_chunk => .{ .agent_thought = try chunk(v) },
        .tool_call => .{ .tool_call = try toolUpdate(arena, v) },
        .tool_call_update => .{ .tool_call_update = try toolUpdate(arena, v) },
        .plan => .{ .plan = .{ .content = .{ .items = try updates.entries(arena, get(v, "entries") orelse return error.BadParams) } } },
        .plan_update => .{ .plan = try updates.plan(arena, get(v, "plan") orelse return error.BadParams) },
        .plan_removed => .{ .plan_removed = try reqString(v, "planId") },
        .available_commands_update => .{ .commands = try updates.commands(arena, get(v, "availableCommands") orelse return error.BadParams) },
        .session_info_update => if (updates.title(v)) |t| .{ .title = t } else .{ .other = kind },
        .usage_update => .{ .usage = try updates.usage(v) },
        .notice => .{ .notice = try updates.notice(v) },
        .config_option_update => .{ .options = try config.read(arena, get(v, "configOptions") orelse return error.BadParams) },
        .current_mode_update => .{ .mode = try reqString(v, "currentModeId") },
    };
}

fn chunk(v: Value) ReadError!Chunk {
    return .{ .content = try content(get(v, "content") orelse return error.BadParams), .message_id = optString(v, "messageId") };
}

/// The permission options `v`, in `arena`.
pub fn options(arena: Allocator, v: Value) ReadError![]const PermissionOption {
    const items = try lsp_types.array(v);
    const out = try arena.alloc(PermissionOption, items.len);
    for (items, out) |i, *o| o.* = .{
        .id = try reqString(i, "optionId"),
        .name = try reqString(i, "name"),
        .kind = enumOf(PermissionKind, i, "kind", .other),
    };
    return out;
}

/// The agent of `initialize`'s result `v`, in `arena`.
pub fn agent(arena: Allocator, v: Value) ReadError!Agent {
    const version = switch (get(v, "protocolVersion") orelse return error.BadParams) {
        .integer => |n| n,
        else => return error.BadParams,
    };
    const caps = get(v, "agentCapabilities");
    const prompt_caps = get(caps, "promptCapabilities");
    const info = get(v, "agentInfo");
    var methods: []AuthMethod = &.{};
    if (get(v, "authMethods")) |m| {
        const items = try lsp_types.array(m);
        methods = try arena.alloc(AuthMethod, items.len);
        for (items, methods) |i, *o| {
            o.* = .{
                .id = try reqString(i, "id"),
                .name = try reqString(i, "name"),
                .description = optString(i, "description") orelse "",
                .kind = enumOf(AuthKind, i, "type", .agent),
                .args = try strings(arena, get(i, "args")),
                .env = try envMap(arena, get(i, "env")),
            };
        }
    }
    return .{
        .version = version,
        .name = optString(info, "name") orelse "",
        .title = optString(info, "title") orelse "",
        .agent_version = optString(info, "version") orelse "",
        .load_session = optBool(caps, "loadSession"),
        .resume_session = has(get(caps, "sessionCapabilities"), "resume"),
        .list_sessions = has(get(caps, "sessionCapabilities"), "list"),
        .image = optBool(prompt_caps, "image"),
        .audio = optBool(prompt_caps, "audio"),
        .embedded_context = optBool(prompt_caps, "embeddedContext"),
        .mcp_http = optBool(get(caps, "mcpCapabilities"), "http"),
        .auth_methods = methods,
    };
}

test {
    _ = @import("_test/types.zig");
}
