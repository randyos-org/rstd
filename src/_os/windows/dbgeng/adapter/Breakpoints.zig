//! The client's breakpoints: on source lines, functions and addresses, with
//! their conditions, hit counts and messages. One whose code is in no
//! module loaded waits for the module.

const std = @import("std");
const Server = @import("../../../../dap/Server.zig");
const types = @import("../../../../dap/types.zig");
const Adapter = @import("Adapter.zig");
const Engine = @import("../Engine.zig");
const Language = @import("../Language.zig");
const hits = @import("hits.zig");
const running = @import("running.zig");

const Allocator = std.mem.Allocator;
const Error = Adapter.Error;
const Request = Server.Request;
const Value = std.json.Value;
const Breakpoints = @This();

const Kind = enum { source, function, instruction };

const Breakpoint = struct {
    /// Its text.
    arena: std.heap.ArenaAllocator.State,
    id: u32,
    kind: Kind,
    /// The source's path, or the function's name.
    name: []const u8,
    line: u32,
    /// An instruction's.
    address: u64,
    condition: []const u8,
    hit: []const u8,
    /// Said instead of stopping, each `{expression}` in it evaluated.
    message: []const u8,
    /// The engine's, once there is code for it.
    engine: ?Engine.Breakpoint = null,
    count: u32 = 0,
    /// Asked for still, in a request that sets its kind's.
    kept: bool = true,

    fn same(x: *const Breakpoint, y: *const Breakpoint) bool {
        return x.kind == y.kind and x.line == y.line and x.address == y.address and std.mem.eql(u8, x.name, y.name) and
            std.mem.eql(u8, x.condition, y.condition) and std.mem.eql(u8, x.hit, y.hit) and std.mem.eql(u8, x.message, y.message);
    }
};

gpa: Allocator,
list: std.ArrayList(Breakpoint) = .empty,
next_id: u32 = 1,
/// The engine's one-shot breakpoints at the program's entry.
entry: std.ArrayList(u32) = .empty,

pub fn deinit(b: *Breakpoints) void {
    for (b.list.items) |*x| b.free(x);
    b.list.deinit(b.gpa);
    b.entry.deinit(b.gpa);
}

fn free(b: *Breakpoints, x: *Breakpoint) void {
    x.arena.promote(b.gpa).deinit();
}

pub fn setSource(s: *Adapter, a: Allocator, r: Request) Error!void {
    const source = types.source(r.arguments) orelse return s.fail(r, "The source is missing.");
    try set(s, a, r, .source, source.path);
}

pub fn setFunctions(s: *Adapter, a: Allocator, r: Request) Error!void {
    try set(s, a, r, .function, "");
}

pub fn setInstructions(s: *Adapter, a: Allocator, r: Request) Error!void {
    try set(s, a, r, .instruction, "");
}

/// The breakpoints of `r` in place of those of `kind`, of the source `path`
/// where they are a source's. One asked for again keeps its count.
fn set(s: *Adapter, a: Allocator, r: Request, kind: Kind, path: []const u8) Error!void {
    const b = &s.breakpoints;
    const e = s.engine orelse return;
    if (e.dump) return s.fail(r, "A crash dump does not run.");
    // the engine takes them only while the program is stopped
    const halted = try running.halt(s, a);
    for (b.list.items) |*x| {
        if (x.kind == kind and (kind != .source or samePath(x.name, path))) x.kept = false;
    }
    const asked = types.list(r.arguments, "breakpoints") catch &.{};
    const ids = try a.alloc(u32, asked.len);
    for (asked, ids) |v, *id| id.* = try b.want(kind, path, v);
    var i: usize = 0;
    while (i < b.list.items.len) {
        const x = &b.list.items[i];
        if (x.kept) {
            i += 1;
            continue;
        }
        if (x.engine) |bp| e.removeBreakpoint(bp.id);
        b.free(x);
        _ = b.list.orderedRemove(i);
    }
    try b.place(s, a);
    const out = try a.alloc(Told, ids.len);
    for (ids, out) |id, *t| t.* = for (b.list.items) |*x| {
        if (x.id == id) break told(x);
    } else .{ .id = id, .verified = false };
    try s.respond(r, .{ .breakpoints = out });
    try running.unhalt(s, a, halted);
}

/// The breakpoint `v` asks for, found or made: its ID.
fn want(b: *Breakpoints, kind: Kind, path: []const u8, v: Value) Allocator.Error!u32 {
    var arena: std.heap.ArenaAllocator = .init(b.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const at = types.address(types.optString(v, "instructionReference") orelse "") orelse 0;
    var new: Breakpoint = .{
        .arena = undefined,
        .id = b.next_id,
        .kind = kind,
        .name = try a.dupe(u8, if (kind == .function) types.optString(v, "name") orelse "" else path),
        .line = std.math.cast(u32, types.optInt(v, "line") orelse 0) orelse 0,
        .address = at +% @as(u64, @bitCast(types.optInt(v, "offset") orelse 0)),
        .condition = try a.dupe(u8, types.optString(v, "condition") orelse ""),
        .hit = try a.dupe(u8, types.optString(v, "hitCondition") orelse ""),
        .message = try a.dupe(u8, types.optString(v, "logMessage") orelse ""),
    };
    for (b.list.items) |*x| if (!x.kept and x.same(&new)) {
        x.kept = true;
        arena.deinit();
        return x.id;
    };
    new.arena = arena.state;
    try b.list.append(b.gpa, new);
    b.next_id += 1;
    return new.id;
}

/// Gives the engine those there is code for and it has not.
fn place(b: *Breakpoints, s: *Adapter, a: Allocator) Error!void {
    const e = s.engine orelse return;
    for (b.list.items) |*x| {
        if (x.engine != null) continue;
        x.engine = switch (x.kind) {
            .source => try e.breakAtLine(a, x.name, x.line),
            .function => try e.breakAtSymbol(a, x.name, .stays),
            .instruction => if (x.address == 0) null else e.breakAtAddress(x.address, .stays) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadText, error.EngineFailed => null,
            },
        };
    }
}

/// Looks again for those without code, after modules came, and tells of
/// each found.
pub fn resolve(b: *Breakpoints, s: *Adapter) Error!void {
    var arena: std.heap.ArenaAllocator = .init(b.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var waiting: std.ArrayList(u32) = .empty;
    for (b.list.items) |*x| if (x.engine == null) try waiting.append(a, x.id);
    if (waiting.items.len == 0) return;
    try b.place(s, a);
    for (b.list.items) |*x| {
        if (x.engine == null or std.mem.findScalar(u32, waiting.items, x.id) == null) continue;
        try s.event("breakpoint", .{ .reason = "changed", .breakpoint = told(x) });
    }
}

const Told = struct {
    id: u32,
    verified: bool,
    message: ?[]const u8 = null,
    reason: ?[]const u8 = null,
    source: ?struct { path: []const u8 } = null,
    line: ?u32 = null,
    instructionReference: ?[]const u8 = null,
};

fn told(x: *const Breakpoint) Told {
    const bp = x.engine orelse return .{ .id = x.id, .verified = false, .reason = "pending", .message = switch (x.kind) {
        .source => "No module loaded has code for this line.",
        .function => "No module loaded has this function.",
        .instruction => "There is no code at this address.",
    } };
    return .{
        .id = x.id,
        .verified = true,
        .source = if (x.kind == .source) .{ .path = x.name } else null,
        .line = if (bp.line != 0) bp.line else null,
    };
}

fn samePath(x: []const u8, y: []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| {
        if (std.ascii.toLower(if (p == '/') '\\' else p) != std.ascii.toLower(if (q == '/') '\\' else q)) return false;
    }
    return true;
}

/// Breakpoints where the program's own code begins, for once; false where
/// there is nowhere to put one.
pub fn setEntry(b: *Breakpoints, s: *Adapter, a: Allocator) Error!bool {
    const e = s.engine orelse return false;
    const list = try e.modules(a);
    if (list.len == 0) return false;
    // the program is the first module
    const stem = std.Io.Dir.path.stem(list[0].path);
    const mains = [_][]const u8{ "main", "wmain", "WinMain", "wWinMain", try a.print("{s}.main", .{stem}) };
    for (mains) |name| {
        const v = try e.global(a, try a.print("{s}!{s}", .{ list[0].name, name })) orelse continue;
        const at = switch (v.place) {
            .memory => |m| m,
            .register, .constant, .nowhere => continue,
        };
        const bp = try e.breakAtAddress(try e.afterPrologue(a, at), .once);
        try b.entry.append(b.gpa, bp.id);
        return true;
    }
    const start = try e.evaluate(a, "@$exentry") orelse return false;
    const bp = try e.breakAtAddress(switch (start) {
        .int => |n| n.value,
        .float => return false,
    }, .once);
    try b.entry.append(b.gpa, bp.id);
    return true;
}

/// Whether the engine's breakpoint `id` was put at the entry.
pub fn isEntry(b: *Breakpoints, id: u32) bool {
    return std.mem.findScalar(u32, b.entry.items, id) != null;
}

/// The breakpoints at `address` that stop `at`, in `a`: null where none
/// does and the program is to go on. Each one's hit counts.
pub fn hitAt(b: *Breakpoints, s: *Adapter, a: Allocator, at: Language.At, address: u64) Error!?[]const u32 {
    const e = s.engine orelse return null;
    var out: std.ArrayList(u32) = .empty;
    for (b.list.items) |*x| {
        const bp = x.engine orelse continue;
        if (bp.address != address) continue;
        if (x.condition.len != 0) switch (try s.options.language.holds(e, a, at, x.condition)) {
            .is => |yes| if (!yes) continue,
            // it stops, for the user to see why
            .failed => |why| try s.tell(a, "important", try a.print("The breakpoint's condition \"{s}\": {s}\n", .{ x.condition, why })),
        };
        x.count += 1;
        if (!hits.stops(x.hit, x.count)) continue;
        if (x.message.len != 0) {
            try s.tell(a, "console", try a.print("{s}\n", .{try hits.message(s, a, at, x.message)}));
            continue;
        }
        try out.append(a, x.id);
    }
    return if (out.items.len == 0) null else out.items;
}
