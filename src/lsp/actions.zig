//! Code actions: the fixes and refactorings a server offers for a range
//! (`textDocument/codeAction`), read from the result in an arena. Each is
//! a `CodeAction`, with its edits and a command to run after them, or a
//! bare `Command`.

const std = @import("std");
const navigation = @import("navigation.zig");
const types = @import("types.zig");
const values = @import("../jsonrpc/__root__.zig").values;

const Allocator = std.mem.Allocator;
const ReadError = values.ReadError;
const Value = std.json.Value;

/// A command the server runs when asked (`workspace/executeCommand`).
pub const Command = struct {
    title: []const u8 = "",
    command: []const u8,
    arguments: Value = .null,
};

pub const Action = struct {
    title: []const u8,
    /// `quickfix`, `refactor.extract` and the like; empty where not given.
    kind: []const u8 = "",
    /// The fix the server prefers for a problem.
    preferred: bool = false,
    /// Why it cannot be taken now, where the server says it cannot.
    disabled: ?[]const u8 = null,
    /// Its edits by document; none where it only runs a command.
    edits: []const navigation.FileEdits = &.{},
    command: ?Command = null,
};

/// The actions of a `textDocument/codeAction` result; none for null.
pub fn codeActions(arena: Allocator, result: Value) ReadError![]const Action {
    if (result == .null) return &.{};
    const list = try values.array(result);
    const out = try arena.alloc(Action, list.len);
    for (list, out) |v, *a| a.* = try action(arena, v);
    return out;
}

fn action(arena: Allocator, v: Value) ReadError!Action {
    const o = try values.object(v);
    const title = try values.string(o.get("title") orelse return error.BadParams);
    const cmd = o.get("command") orelse Value.null;
    // a bare `Command`: its `command` is the command's name
    if (cmd == .string) return .{ .title = title, .command = try command(v) };
    var a: Action = .{ .title = title };
    if (o.get("kind")) |k| a.kind = try values.string(k);
    if (o.get("isPreferred")) |p| a.preferred = p == .bool and p.bool;
    if (o.get("disabled")) |d| a.disabled = if (values.object(d)) |dd| if (dd.get("reason")) |r| try values.string(r) else "" else |_| "";
    if (o.get("edit")) |e| a.edits = try navigation.workspaceEdit(arena, e);
    if (cmd != .null) a.command = try command(cmd);
    return a;
}

fn command(v: Value) ReadError!Command {
    const o = try values.object(v);
    return .{
        .title = if (o.get("title")) |t| try values.string(t) else "",
        .command = try values.string(o.get("command") orelse return error.BadParams),
        .arguments = o.get("arguments") orelse .null,
    };
}

test {
    _ = @import("_test/actions.zig");
}
