//! What an agent says of a session beside its messages and tool calls
//! (schema 1.39.1): its plans ("Agent Plan"), its slash commands ("Slash
//! Commands"), its title, the tokens it used, and notices.

const std = @import("std");
const lsp_types = @import("../lsp/types.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const get = lsp_types.get;
const optString = lsp_types.optString;
const reqString = lsp_types.reqString;
const enumOf = lsp_types.enumOf;
pub const ReadError = lsp_types.ReadError;

pub const Priority = enum { high, medium, low };
pub const PlanStatus = enum { pending, in_progress, completed };
pub const PlanEntry = struct { content: []const u8, priority: Priority = .medium, status: PlanStatus = .pending };

/// A plan, whole: entries, or Markdown with the file that holds it, if any.
pub const Plan = struct {
    /// The agent's ID of it; empty for the one plan of a `plan` update.
    id: []const u8 = "",
    content: union(enum) {
        items: []const PlanEntry,
        markdown: struct { text: []const u8, path: ?[]const u8 },
    },

    pub fn copy(self: Plan, a: Allocator) Allocator.Error!Plan {
        return .{ .id = try a.dupe(u8, self.id), .content = switch (self.content) {
            .items => |list| blk: {
                const out = try a.alloc(PlanEntry, list.len);
                for (list, out) |e, *c| c.* = .{ .content = try a.dupe(u8, e.content), .priority = e.priority, .status = e.status };
                break :blk .{ .items = out };
            },
            .markdown => |m| .{ .markdown = .{ .text = try a.dupe(u8, m.text), .path = if (m.path) |p| try a.dupe(u8, p) else null } },
        } };
    }
};

/// A command the user may run by the prompt `/name input`; `hint` for the
/// input, where it takes one.
pub const Command = struct { name: []const u8, description: []const u8, hint: ?[]const u8 = null };

pub const Cost = struct { amount: f64, currency: []const u8 };

/// The tokens in the context, of its size, and what the session cost.
pub const Usage = struct { used: u64, size: u64, cost: ?Cost = null };

pub const Severity = enum { info, warning, @"error", other };
pub const Notice = struct { severity: Severity, title: []const u8, description: []const u8 = "" };

/// The entries of the array `v`, in `arena`.
pub fn entries(arena: Allocator, v: Value) ReadError![]const PlanEntry {
    const items = try lsp_types.array(v);
    const out = try arena.alloc(PlanEntry, items.len);
    for (items, out) |i, *o| o.* = .{
        .content = try reqString(i, "content"),
        .priority = enumOf(Priority, i, "priority", .medium),
        .status = enumOf(PlanStatus, i, "status", .pending),
    };
    return out;
}

/// The plan `v` of a `plan_update`; `error.BadParams` for a type not known.
pub fn plan(arena: Allocator, v: Value) ReadError!Plan {
    const Type = enum { items, markdown };
    const id = try reqString(v, "planId");
    return switch (std.meta.stringToEnum(Type, try reqString(v, "type")) orelse return error.BadParams) {
        .items => .{ .id = id, .content = .{ .items = try entries(arena, get(v, "entries") orelse return error.BadParams) } },
        .markdown => .{ .id = id, .content = .{ .markdown = .{ .text = try reqString(v, "content"), .path = optString(v, "path") } } },
    };
}

/// The commands of the array `v`, in `arena`.
pub fn commands(arena: Allocator, v: Value) ReadError![]const Command {
    const items = try lsp_types.array(v);
    const out = try arena.alloc(Command, items.len);
    for (items, out) |i, *o| o.* = .{ .name = try reqString(i, "name"), .description = optString(i, "description") orelse "", .hint = optString(get(i, "input"), "hint") };
    return out;
}

pub fn usage(v: Value) ReadError!Usage {
    return .{ .used = try count(v, "used"), .size = try count(v, "size"), .cost = cost(get(v, "cost")) };
}

fn cost(v: ?Value) ?Cost {
    const amount: f64 = switch (get(v, "amount") orelse return null) {
        .integer => |n| @floatFromInt(n),
        .float => |x| x,
        else => return null,
    };
    return .{ .amount = amount, .currency = optString(v, "currency") orelse return null };
}

fn count(v: Value, name: []const u8) ReadError!u64 {
    return switch (get(v, name) orelse return error.BadParams) {
        .integer => |n| std.math.cast(u64, n) orelse error.BadParams,
        else => error.BadParams,
    };
}

pub fn notice(v: Value) ReadError!Notice {
    return .{ .severity = enumOf(Severity, v, "severity", .other), .title = try reqString(v, "title"), .description = optString(v, "description") orelse "" };
}

/// The title of a `session_info_update`: empty where it is cleared, null
/// where it stays.
pub fn title(v: Value) ?[]const u8 {
    if (v != .object) return null;
    return switch (v.object.get("title") orelse return null) {
        .string => |s| s,
        .null => "",
        else => null,
    };
}
test {
    _ = @import("_test/updates.zig");
}
