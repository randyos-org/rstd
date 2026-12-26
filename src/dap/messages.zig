//! The Debug Adapter Protocol's messages (`ProtocolMessage`): a request
//! (its `seq`, a command and its arguments), a response to one (its own
//! `seq`, the request's, whether it succeeded, and a body or a message),
//! and an event (its `seq`, a name and a body). Bodies are written from Zig
//! values by `std.json` and read into `std.json.Value`s; members a reader
//! does not know are passed over.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const Message = union(enum) {
    request: struct { seq: i64, command: []const u8, arguments: ?Value },
    /// `message` is the error's text where it failed, or a short reason
    /// (`cancelled`, `notStopped`); `body` may hold an `error` then.
    response: struct { seq: i64, request_seq: i64, success: bool, command: []const u8, message: ?[]const u8, body: ?Value },
    event: struct { seq: i64, event: []const u8, body: ?Value },
};

pub const ParseError = Allocator.Error || error{
    /// The body is not JSON.
    NotJson,
    /// The body is JSON but not a message of the protocol.
    NotAMessage,
};

/// The message `body` holds, its strings and values in `arena`.
pub fn parse(arena: Allocator, body: []const u8) ParseError!Message {
    const root = std.json.parseFromSliceLeaky(Value, arena, body, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotJson,
    };
    const obj = switch (root) {
        .object => |o| o,
        else => return error.NotAMessage,
    };
    const seq = int(obj.get("seq")) orelse return error.NotAMessage;
    const kind = str(obj.get("type")) orelse return error.NotAMessage;
    if (std.mem.eql(u8, kind, "request")) return .{ .request = .{
        .seq = seq,
        .command = str(obj.get("command")) orelse return error.NotAMessage,
        .arguments = obj.get("arguments"),
    } };
    if (std.mem.eql(u8, kind, "response")) return .{ .response = .{
        .seq = seq,
        .request_seq = int(obj.get("request_seq")) orelse return error.NotAMessage,
        .success = switch (obj.get("success") orelse return error.NotAMessage) {
            .bool => |b| b,
            else => return error.NotAMessage,
        },
        .command = str(obj.get("command")) orelse return error.NotAMessage,
        .message = str(obj.get("message")),
        .body = obj.get("body"),
    } };
    if (std.mem.eql(u8, kind, "event")) return .{ .event = .{
        .seq = seq,
        .event = str(obj.get("event")) orelse return error.NotAMessage,
        .body = obj.get("body"),
    } };
    return error.NotAMessage;
}

fn int(v: ?Value) ?i64 {
    return switch (v orelse return null) {
        .integer => |n| n,
        else => null,
    };
}

fn str(v: ?Value) ?[]const u8 {
    return switch (v orelse return null) {
        .string => |s| s,
        else => null,
    };
}

const options: std.json.Stringify.Options = .{ .emit_null_optional_fields = false };

fn Optional(comptime T: type) type {
    return if (T == @TypeOf(null)) ?u8 else ?T;
}

/// `v` as an optional, so that a `null` given is left out of the body.
fn optional(v: anytype) Optional(@TypeOf(v)) {
    return if (@TypeOf(v) == @TypeOf(null)) null else v;
}

/// The body of request `seq`, in `gpa`; `arguments` null for none.
pub fn request(gpa: Allocator, seq: i64, command: []const u8, arguments: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{ .seq = seq, .type = "request", .command = command, .arguments = optional(arguments) }, options);
}

/// The body of a response that succeeded, with `body` (null for none).
pub fn response(gpa: Allocator, seq: i64, request_seq: i64, command: []const u8, body: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{ .seq = seq, .type = "response", .request_seq = request_seq, .success = true, .command = command, .body = optional(body) }, options);
}

/// The body of a response that failed, saying why in `message`.
pub fn errorResponse(gpa: Allocator, seq: i64, request_seq: i64, command: []const u8, message: []const u8) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{
        .seq = seq,
        .type = "response",
        .request_seq = request_seq,
        .success = false,
        .command = command,
        .message = message,
        .body = .{ .@"error" = .{ .id = 1, .format = message } },
    }, options);
}

/// The body of event `name`, with `body` (null for none).
pub fn event(gpa: Allocator, seq: i64, name: []const u8, body: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{ .seq = seq, .type = "event", .event = name, .body = optional(body) }, options);
}

test {
    _ = @import("_test/messages.zig");
}
