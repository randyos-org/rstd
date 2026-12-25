//! The Debug Adapter Protocol's events a client acts on (version 1.71):
//! `initialized`, `stopped`, `continued`, `thread`, `module`, `output`,
//! `breakpoint`, `process`, `exited` and `terminated`, read from their
//! bodies; any other event is passed over. Values of a string enumeration
//! not known are read as `other`.

const std = @import("std");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const StopReason = enum {
    step,
    breakpoint,
    exception,
    pause,
    entry,
    goto,
    @"function breakpoint",
    @"data breakpoint",
    @"instruction breakpoint",
    other,
};

pub const Stopped = struct {
    reason: StopReason,
    /// The reason as the adapter wrote it.
    reason_text: []const u8,
    description: ?[]const u8 = null,
    /// Null where no thread is named.
    thread: ?i64 = null,
    all_threads: bool = false,
    /// An exception's text.
    text: ?[]const u8 = null,
    hit_breakpoints: []const i64 = &.{},
};

pub const ThreadReason = enum { started, exited, other };
pub const ModuleReason = enum { new, changed, removed, other };
pub const BreakpointReason = enum { new, changed, removed, other };
pub const OutputCategory = enum { console, important, stdout, stderr, telemetry, other };

pub const Event = union(enum) {
    initialized,
    stopped: Stopped,
    /// `all` unless the adapter says only `thread` goes on.
    continued: struct { thread: i64, all: bool },
    thread: struct { reason: ThreadReason, thread: i64 },
    module: struct { reason: ModuleReason, module: types.Module },
    output: struct { category: OutputCategory, output: []const u8 },
    breakpoint: struct { reason: BreakpointReason, breakpoint: types.Breakpoint },
    /// The debuggee, by its name, its process ID where it has one, and the
    /// bits of its addresses where the adapter says them.
    process: struct { name: []const u8, id: ?i64 = null, pointer_size: ?i64 = null },
    /// The debuggee's exit code.
    exited: i64,
    terminated,
};

const Name = enum { initialized, stopped, continued, thread, module, output, breakpoint, process, exited, terminated };

/// The event `name` with `body`, in `arena`; null for one not known.
pub fn read(arena: Allocator, name: []const u8, body: ?Value) types.ReadError!?Event {
    const n = std.meta.stringToEnum(Name, name) orelse return null;
    return switch (n) {
        .initialized => .initialized,
        .stopped => .{ .stopped = try stopped(arena, body) },
        .continued => .{ .continued = .{
            .thread = types.optInt(body, "threadId") orelse return error.BadParams,
            .all = if (types.get(body, "allThreadsContinued")) |b| b != .bool or b.bool else true,
        } },
        .thread => .{ .thread = .{
            .reason = types.enumOf(ThreadReason, body, "reason", .other),
            .thread = types.optInt(body, "threadId") orelse return error.BadParams,
        } },
        .module => .{ .module = .{
            .reason = types.enumOf(ModuleReason, body, "reason", .other),
            .module = try types.module(types.get(body, "module") orelse return error.BadParams),
        } },
        .output => .{ .output = .{
            .category = types.enumOf(OutputCategory, body, "category", .console),
            .output = try types.reqString(body, "output"),
        } },
        .breakpoint => .{ .breakpoint = .{
            .reason = types.enumOf(BreakpointReason, body, "reason", .other),
            .breakpoint = try types.breakpoint(types.get(body, "breakpoint") orelse return error.BadParams),
        } },
        .process => .{ .process = .{
            .name = types.optString(body, "name") orelse "",
            .id = types.optInt(body, "systemProcessId"),
            .pointer_size = types.optInt(body, "pointerSize"),
        } },
        .exited => .{ .exited = types.optInt(body, "exitCode") orelse return error.BadParams },
        .terminated => .terminated,
    };
}

fn stopped(arena: Allocator, body: ?Value) types.ReadError!Stopped {
    const reason = try types.reqString(body, "reason");
    const hits = try types.list(body, "hitBreakpointIds");
    const ids = try arena.alloc(i64, hits.len);
    for (hits, ids) |v, *d| d.* = switch (v) {
        .integer => |i| i,
        else => return error.BadParams,
    };
    const all = types.get(body, "allThreadsStopped");
    return .{
        .reason = std.meta.stringToEnum(StopReason, reason) orelse .other,
        .reason_text = reason,
        .description = types.optString(body, "description"),
        .thread = types.optInt(body, "threadId"),
        .all_threads = if (all) |b| b == .bool and b.bool else false,
        .text = types.optString(body, "text"),
        .hit_breakpoints = ids,
    };
}

test {
    _ = @import("_test/events.zig");
}
