//! The server's side of the Model Context Protocol: tools listed and
//! called, for clients of both eras. A modern client (revision
//! 2026-07-28) sends its version in each request's `_meta` and may ask
//! `server/discover`; a legacy one (2025-11-25 and earlier) opens with the
//! `initialize` handshake, and is answered in the version it agreed
//! (the revision's "Versioning and Compatibility"). The messages are
//! `jsonrpc`'s; the transport is the caller's (`lines` for stdio).
//! The server answers what it can itself and hands tool calls to its
//! caller, who answers them with `toolResult`.

const std = @import("std");
const rstd = @import("rstd");
const jsonrpc = rstd.jsonrpc;

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Server = @This();

/// The modern revision served.
pub const modern_version = "2026-07-28";
/// The legacy revisions a handshake may agree, the newest first.
pub const legacy_versions = [_][]const u8{ "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };

/// `_meta`'s key for a modern request's version.
pub const version_key = "io.modelcontextprotocol/protocolVersion";

/// JSON-RPC's error codes, and MCP's for a version not served.
pub const invalid_params = -32602;
pub const unsupported_version = -32022;

/// The schema of a tool that takes no arguments.
pub const no_arguments = "{\"type\":\"object\",\"additionalProperties\":false}";

pub const Tool = struct {
    name: []const u8,
    /// For the model: what the tool gives.
    description: []const u8,
    /// The JSON Schema of its arguments, as JSON text.
    input_schema: []const u8 = no_arguments,
    /// Set for a tool that changes nothing (MCP's `readOnlyHint`).
    read_only: bool = true,
};

pub const Info = struct {
    name: []const u8,
    version: []const u8,
    /// For the model: how to use the server; empty for none.
    instructions: []const u8 = "",
};

/// A tool called, for the caller to answer by `id`.
pub const Call = struct { id: jsonrpc.Id, name: []const u8, arguments: ?Value };

pub const Outcome = union(enum) {
    /// Nothing to answer: a notification, or a message that was not one.
    none,
    /// The answer to write back, in the arena given.
    reply: []u8,
    /// A tool call, to answer with `toolResult`.
    call: Call,
    /// The client canceled its request of this ID.
    canceled: jsonrpc.Id,
};

info: Info,
tools: []const Tool,
/// The legacy revision agreed, an index into `legacy_versions`; null until
/// an `initialize` (a modern client never sends one).
legacy: ?usize = null,

/// What to do for the message `body`, its strings in `arena`.
pub fn handle(self: *Server, arena: Allocator, body: []const u8) Allocator.Error!Outcome {
    const msg = jsonrpc.parse(arena, body) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // JSON-RPC's parse error and invalid request, with no ID to answer
        error.NotJson => return .{ .reply = try errorBody(arena, null, -32700, "Parse error", null) },
        error.NotAMessage => return .{ .reply = try errorBody(arena, null, -32600, "Invalid request", null) },
    };
    switch (msg) {
        .response => return .none,
        .notification => |n| {
            if (!std.mem.eql(u8, n.method, "notifications/cancelled")) return .none;
            const id = field(n.params, "requestId") orelse return .none;
            return switch (id) {
                .integer => |i| .{ .canceled = .{ .number = i } },
                .string => |s| .{ .canceled = .{ .string = s } },
                else => .none,
            };
        },
        .request => |r| return self.request(arena, r.id, r.method, r.params),
    }
}

fn request(self: *Server, arena: Allocator, id: jsonrpc.Id, method: []const u8, params: ?Value) Allocator.Error!Outcome {
    if (std.mem.eql(u8, method, "initialize")) return .{ .reply = try self.initialize(arena, id, params) };
    // a modern request names its version; one not served is refused
    if (field(field(params, "_meta"), version_key)) |v| {
        const ok = v == .string and std.mem.eql(u8, v.string, modern_version);
        if (!ok) return .{ .reply = try errorBody(arena, id, unsupported_version, "Unsupported protocol version", .{
            .supported = supportedVersions(),
            .requested = if (v == .string) v.string else "",
        }) };
    }
    if (std.mem.eql(u8, method, "ping")) return .{ .reply = try jsonrpc.response(arena, id, .{ .resultType = "complete" }) };
    if (std.mem.eql(u8, method, "server/discover")) return .{ .reply = try jsonrpc.response(arena, id, .{
        .resultType = "complete",
        .supportedVersions = supportedVersions(),
        .capabilities = .{ .tools = Empty{} },
        .instructions = self.instructionsOrNull(),
        ._meta = .{ .@"io.modelcontextprotocol/serverInfo" = .{ .name = self.info.name, .version = self.info.version } },
    }) };
    if (std.mem.eql(u8, method, "tools/list")) return .{ .reply = try self.list(arena, id) };
    if (std.mem.eql(u8, method, "tools/call")) {
        const name = field(params, "name") orelse return .{ .reply = try errorBody(arena, id, invalid_params, "A tool call names its tool", null) };
        if (name != .string) return .{ .reply = try errorBody(arena, id, invalid_params, "A tool's name is a string", null) };
        for (self.tools) |t| if (std.mem.eql(u8, t.name, name.string)) return .{ .call = .{ .id = id, .name = t.name, .arguments = field(params, "arguments") } };
        return .{ .reply = try errorBody(arena, id, invalid_params, try arena.print("Unknown tool: {s}", .{name.string}), null) };
    }
    return .{ .reply = try errorBody(arena, id, jsonrpc.method_not_found, "Method not found", null) };
}

/// The handshake's answer: the version the client asked if it is served,
/// else the newest legacy one.
fn initialize(self: *Server, arena: Allocator, id: jsonrpc.Id, params: ?Value) Allocator.Error![]u8 {
    var agreed: usize = 0;
    if (field(params, "protocolVersion")) |v| if (v == .string) {
        for (legacy_versions, 0..) |l, i| {
            if (std.mem.eql(u8, l, v.string)) agreed = i;
        }
    };
    self.legacy = agreed;
    return jsonrpc.response(arena, id, .{
        .protocolVersion = legacy_versions[agreed],
        .capabilities = .{ .tools = Empty{} },
        .serverInfo = .{ .name = self.info.name, .version = self.info.version },
        .instructions = self.instructionsOrNull(),
    });
}

fn list(self: *const Server, arena: Allocator, id: jsonrpc.Id) Allocator.Error![]u8 {
    const Entry = struct {
        name: []const u8,
        description: []const u8,
        inputSchema: Raw,
        annotations: struct { readOnlyHint: bool },
    };
    const entries = try arena.alloc(Entry, self.tools.len);
    for (self.tools, entries) |t, *e| e.* = .{
        .name = t.name,
        .description = t.description,
        .inputSchema = .{ .text = t.input_schema },
        .annotations = .{ .readOnlyHint = t.read_only },
    };
    return jsonrpc.response(arena, id, .{ .resultType = "complete", .tools = entries });
}

fn instructionsOrNull(self: *const Server) ?[]const u8 {
    return if (self.info.instructions.len == 0) null else self.info.instructions;
}

fn supportedVersions() [1 + legacy_versions.len][]const u8 {
    return .{modern_version} ++ legacy_versions;
}

/// The answer to a tool call: `text` as its one text content, a tool's
/// own error (for the model to read) if `is_error`, in `gpa`.
pub fn toolResult(gpa: Allocator, id: jsonrpc.Id, text: []const u8, is_error: bool) Allocator.Error![]u8 {
    return toolResultTexts(gpa, id, &.{text}, is_error);
}

/// The answer to a tool call: each of `texts` a text content, in order.
pub fn toolResultTexts(gpa: Allocator, id: jsonrpc.Id, texts: []const []const u8, is_error: bool) Allocator.Error![]u8 {
    const Content = struct { type: []const u8 = "text", text: []const u8 };
    const content = try gpa.alloc(Content, texts.len);
    defer gpa.free(content);
    for (content, texts) |*c, t| c.* = .{ .text = t };
    return jsonrpc.response(gpa, id, .{
        .resultType = "complete",
        .content = content,
        .isError = is_error,
    });
}

/// A JSON-RPC error with `data` (`null` for none), its ID null where the
/// request could not be read, in `gpa`.
pub fn errorBody(gpa: Allocator, id: ?jsonrpc.Id, code: i64, message: []const u8, data: anytype) Allocator.Error![]u8 {
    const options: std.json.Stringify.Options = .{ .emit_null_optional_fields = false };
    const the_id: MaybeId = .{ .id = id };
    if (@TypeOf(data) == @TypeOf(null)) return std.json.Stringify.valueAlloc(gpa, .{
        .jsonrpc = "2.0",
        .id = the_id,
        .@"error" = .{ .code = code, .message = message },
    }, options);
    return std.json.Stringify.valueAlloc(gpa, .{
        .jsonrpc = "2.0",
        .id = the_id,
        .@"error" = .{ .code = code, .message = message, .data = data },
    }, options);
}

/// An ID written as `null` where there is none.
const MaybeId = struct {
    id: ?jsonrpc.Id,

    pub fn jsonStringify(self: MaybeId, jw: anytype) !void {
        if (self.id) |i| try jw.write(i) else try jw.write(null);
    }
};

/// An object with no members, `{}` (an empty tuple is written `[]`).
const Empty = struct {};

/// JSON text written as it is.
const Raw = struct {
    text: []const u8,

    pub fn jsonStringify(self: Raw, jw: anytype) !void {
        try jw.print("{s}", .{self.text});
    }
};

/// The member `name` of `v` if it is an object.
pub fn field(v: ?Value, name: []const u8) ?Value {
    const o = v orelse return null;
    return switch (o) {
        .object => |m| m.get(name),
        else => null,
    };
}

test {
    _ = @import("_test/Server.zig");
}
