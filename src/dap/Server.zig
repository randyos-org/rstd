//! The adapter's side of one connection to a client (the Debug Adapter
//! Protocol, version 1.71): what each message of the client's asks, and the
//! bodies of the answers and events an adapter writes, each with the next
//! `seq`. The transport is the caller's, as `Client`'s is: a body is framed
//! as the Language Server Protocol frames it (`lsp.base`). An adapter makes
//! no requests of the client here, so the client's answers are passed over.

const std = @import("std");
const messages = @import("messages.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Server = @This();

next_seq: i64 = 1,

/// A request of the client's, its strings and values in the arena given to
/// `read`.
pub const Request = struct {
    seq: i64,
    command: []const u8,
    arguments: ?Value,
};

/// The request `body` is; null for another message, or none that can be
/// read, which cannot be answered.
pub fn read(arena: Allocator, body: []const u8) Allocator.Error!?Request {
    const m = messages.parse(arena, body) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotJson, error.NotAMessage => return null,
    };
    return switch (m) {
        .request => |r| .{ .seq = r.seq, .command = r.command, .arguments = r.arguments },
        .response, .event => null,
    };
}

fn nextSeq(self: *Server) i64 {
    defer self.next_seq += 1;
    return self.next_seq;
}

/// The answer to `r`, done, with `body` (null for none), in `gpa`.
pub fn respond(self: *Server, gpa: Allocator, r: Request, body: anytype) Allocator.Error![]u8 {
    return messages.response(gpa, self.nextSeq(), r.seq, r.command, body);
}

/// The answer to `r`, which failed, saying why in `message`, in `gpa`.
pub fn fail(self: *Server, gpa: Allocator, r: Request, message: []const u8) Allocator.Error![]u8 {
    return messages.errorResponse(gpa, self.nextSeq(), r.seq, r.command, message);
}

/// The event `name`, with `body` (null for none), in `gpa`.
pub fn event(self: *Server, gpa: Allocator, name: []const u8, body: anytype) Allocator.Error![]u8 {
    return messages.event(gpa, self.nextSeq(), name, body);
}

/// `text` as a message can hold it: its bytes that are no UTF-8 replaced,
/// in `arena` where there are any.
pub fn validText(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.unicode.utf8ValidateSlice(text)) return text;
    return arena.print("{f}", .{std.unicode.fmtUtf8(text)});
}

test {
    _ = @import("_test/Server.zig");
}
