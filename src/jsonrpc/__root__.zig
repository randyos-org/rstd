//! JSON-RPC 2.0 messages, as the Language Server Protocol, the Model Context
//! Protocol, and the Agent Client Protocol send them: a
//! request (an ID, a method and its parameters), a response to one (its
//! ID and a result or an error), and a notification (a method and its
//! parameters, no answer). Bodies are written from Zig values by
//! `std.json` and read into `std.json.Value`s, which `values` reads.

const std = @import("std");

pub const values = @import("values.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// A request's ID: a number or a string.
pub const Id = union(enum) {
    number: i64,
    string: []const u8,

    pub fn jsonStringify(self: Id, jw: anytype) !void {
        switch (self) {
            .number => |n| try jw.write(n),
            .string => |s| try jw.write(s),
        }
    }

    pub fn eql(a: Id, b: Id) bool {
        return switch (a) {
            .number => |n| b == .number and b.number == n,
            .string => |s| b == .string and std.mem.eql(u8, b.string, s),
        };
    }
};

/// Parameters that are an empty object, `{}`.
pub const empty: struct {} = .{};

pub const ResponseError = struct {
    code: i64,
    message: []const u8,
};

pub const Message = union(enum) {
    request: struct { id: Id, method: []const u8, params: ?Value },
    notification: struct { method: []const u8, params: ?Value },
    /// The ID is null when the request it answers could not be read.
    response: struct { id: ?Id, result: ?Value, err: ?ResponseError },
};

pub const ParseError = Allocator.Error || error{
    /// The body is not JSON.
    NotJson,
    /// The body is JSON but not a JSON-RPC message.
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
    const id: ?Id = if (obj.get("id")) |v| switch (v) {
        .integer => |n| .{ .number = n },
        .string => |s| .{ .string = s },
        .null => null,
        else => return error.NotAMessage,
    } else null;
    if (obj.get("method")) |m| {
        const method = switch (m) {
            .string => |s| s,
            else => return error.NotAMessage,
        };
        const params = obj.get("params");
        if (id) |i| return .{ .request = .{ .id = i, .method = method, .params = params } };
        return .{ .notification = .{ .method = method, .params = params } };
    }
    var err: ?ResponseError = null;
    if (obj.get("error")) |e| {
        const eo = switch (e) {
            .object => |o| o,
            else => return error.NotAMessage,
        };
        err = .{
            .code = if (eo.get("code")) |c| switch (c) {
                .integer => |n| n,
                else => 0,
            } else 0,
            .message = if (eo.get("message")) |s| switch (s) {
                .string => |t| t,
                else => "",
            } else "",
        };
    }
    if (err == null and obj.get("result") == null) return error.NotAMessage;
    return .{ .response = .{ .id = id, .result = obj.get("result"), .err = err } };
}

const options: std.json.Stringify.Options = .{ .emit_null_optional_fields = false };

/// The body of a request, in `gpa`.
pub fn request(gpa: Allocator, id: Id, method: []const u8, params: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{ .jsonrpc = "2.0", .id = id, .method = method, .params = params }, options);
}

/// The body of a notification, in `gpa`.
pub fn notification(gpa: Allocator, method: []const u8, params: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{ .jsonrpc = "2.0", .method = method, .params = params }, options);
}

/// The body of a response with `result`, in `gpa`.
pub fn response(gpa: Allocator, id: Id, result: anytype) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{ .jsonrpc = "2.0", .id = id, .result = result }, options);
}

/// The body of a response with an error, in `gpa`.
pub fn errorResponse(gpa: Allocator, id: Id, code: i64, message: []const u8) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(gpa, .{ .jsonrpc = "2.0", .id = id, .@"error" = ResponseError{ .code = code, .message = message } }, options);
}

/// JSON-RPC's error code for a method the receiver does not have.
pub const method_not_found = -32601;

test {
    _ = values;
    _ = @import("_test/jsonrpc.zig");
}
