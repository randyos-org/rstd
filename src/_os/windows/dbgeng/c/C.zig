//! C's and C++'s values, for the adapter: the frame's parameters and
//! locals, structures by their members, arrays by their elements, pointers
//! by what they point to, and expressions of names (`path.zig`), else by
//! the engine's own C++ evaluator.

const std = @import("std");
const Engine = @import("../Engine.zig");
const Language = @import("../Language.zig");
const format = @import("format.zig");
const item = @import("item.zig");
const path_mod = @import("path.zig");
const write = @import("write.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const Item = item.Item;
const Value = Language.Value;
const C = @This();

gpa: Allocator,
/// What was given out a reference, one more than its place here.
nodes: std.ArrayList(Node) = .empty,
/// The nodes' text.
arena: std.heap.ArenaAllocator,

const Node = union(enum) {
    scope: struct { at: Language.At, kind: Language.ScopeKind },
    value: struct { item: Item, path: []const u8 },
};

/// The elements of an array given where not asked for a part of them.
const max_elements = 1000;

pub fn init(gpa: Allocator) C {
    return .{ .gpa = gpa, .arena = .init(gpa) };
}

pub fn deinit(c: *C) void {
    c.nodes.deinit(c.gpa);
    c.arena.deinit();
}

pub fn language(c: *C) Language {
    return .{ .ctx = c, .vtable = &.{
        .scopes = &scopes,
        .children = &children,
        .evaluate = &evaluate,
        .setChild = &setChild,
        .assign = &assign,
        .holds = &holds,
        .resumed = &resumed,
    } };
}

fn self(ctx: *anyopaque) *C {
    return @ptrCast(@alignCast(ctx));
}

fn resumed(ctx: *anyopaque) void {
    const c = self(ctx);
    c.nodes.clearRetainingCapacity();
    _ = c.arena.reset(.retain_capacity);
}

fn add(c: *C, n: Node) Allocator.Error!u32 {
    try c.nodes.append(c.gpa, n);
    return @intCast(c.nodes.items.len);
}

fn scopes(ctx: *anyopaque, e: *Engine, a: Allocator, at: Language.At) Error![]const Language.Scope {
    const c = self(ctx);
    var parameters = false;
    for (try e.variables(a, at.thread, at.index)) |v| parameters = parameters or v.parameter;
    var out: std.ArrayList(Language.Scope) = .empty;
    if (parameters) try out.append(a, .{ .name = "Arguments", .kind = .arguments, .reference = try c.add(.{ .scope = .{ .at = at, .kind = .arguments } }) });
    try out.append(a, .{ .name = "Locals", .kind = .locals, .reference = try c.add(.{ .scope = .{ .at = at, .kind = .locals } }) });
    return out.items;
}

fn children(ctx: *anyopaque, e: *Engine, a: Allocator, reference: u32, range: Language.Range) Error![]const Value {
    const c = self(ctx);
    if (reference == 0 or reference > c.nodes.items.len) return &.{};
    var out: std.ArrayList(Value) = .empty;
    switch (c.nodes.items[reference - 1]) {
        .scope => |s| for (try e.variables(a, s.at.thread, s.at.index)) |v| {
            if (v.parameter != (s.kind == .arguments) or v.name.len == 0) continue;
            // a name of an inner block hides an outer one's
            const hidden = for (out.items) |o| {
                if (std.mem.eql(u8, o.name, v.name)) break true;
            } else false;
            var shown = try c.show(e, a, v.name, if (hidden) "" else v.name, .{ .place = v.place, .type = v.type });
            if (hidden) shown.name = try a.print("{s} (outer)", .{v.name});
            try out.append(a, shown);
        },
        .value => |v| try c.parts(e, a, &out, v.item, v.path, range),
    }
    if (out.items.len == 0 or range.count == 0) return out.items;
    return out.items[0..@min(out.items.len, range.count)];
}

/// The parts of `i`, which the expression `path` names.
fn parts(c: *C, e: *Engine, a: Allocator, out: *std.ArrayList(Value), i: Item, path: []const u8, range: Language.Range) Error!void {
    switch (e.shape(i.type)) {
        .structure => for (try e.members(a, i.type)) |m| {
            const inner = i.part(m.offset, m.type, m.bits);
            // a class it is made from, and a member without a name, have
            // members that are named as its own
            const sub = if (path.len == 0) "" else if (m.base_class or m.name.len == 0) path else try a.print("{s}.{s}", .{ path, m.name });
            try out.append(a, try c.show(e, a, if (m.name.len == 0) "<unnamed>" else m.name, sub, inner));
        },
        .array => |r| {
            const size = e.typeInfo(u64, r.of, .TI_GET_LENGTH) orelse return;
            const count = if (range.count == 0) max_elements else range.count;
            const from = @min(range.start, r.count);
            for (from..from + @min(r.count - from, count)) |n| {
                const name = try a.print("[{d}]", .{n});
                const sub = if (path.len == 0) "" else try a.print("{s}{s}", .{ path, name });
                try out.append(a, try c.show(e, a, name, sub, i.part(n * size, r.of, null)));
            }
        },
        .pointer => |p| {
            const at = i.int(e, p.size) orelse return;
            const to: Item = .{ .place = .{ .memory = at }, .type = p.to };
            // a structure's members at once, as they are looked for
            if (e.shape(p.to) == .structure) return c.parts(e, a, out, to, if (path.len == 0) "" else try a.print("(*{s})", .{path}), range);
            const name = try a.print("*{s}", .{path});
            try out.append(a, try c.show(e, a, name, if (path.len == 0) "" else name, to));
        },
        .base, .enumeration, .function, .unknown => {},
    }
}

/// `i` as the adapter tells it, with a reference where it has parts.
fn show(c: *C, e: *Engine, a: Allocator, name: []const u8, path: []const u8, i: Item) Error!Value {
    var v: Value = .{ .name = name, .path = path, .text = try format.text(e, a, i) };
    switch (i.kind) {
        .address_of => {
            v.type = try a.print("{s}*", .{try e.typeName(a, i.type)});
            v.address = i.place.constant;
            return v;
        },
        .number => return v,
        .value => {},
    }
    v.type = try e.typeName(a, i.type);
    if (i.place == .memory) v.address = i.place.memory;
    const has_parts = switch (e.shape(i.type)) {
        .structure => i.place != .nowhere,
        .array => |r| parts: {
            v.indexed = r.count;
            break :parts r.count != 0 and i.place != .nowhere;
        },
        .pointer => |p| parts: {
            const at = i.int(e, p.size) orelse break :parts false;
            v.address = at;
            var one: [1]u8 = undefined;
            if (e.read(at, &one) == 0) break :parts false;
            break :parts switch (e.shape(p.to)) {
                .base => |b| b.size != 0 and b.kind != .none and b.kind != .void,
                .structure => (try e.members(a, p.to)).len != 0,
                .pointer, .array, .enumeration => true,
                .function, .unknown => false,
            };
        },
        .base, .enumeration, .function, .unknown => false,
    };
    if (has_parts) v.reference = try c.add(.{ .value = .{ .item = i, .path = try c.arena.allocator().dupe(u8, path) } });
    return v;
}

fn evaluate(ctx: *anyopaque, e: *Engine, a: Allocator, at: ?Language.At, text: []const u8, use: Language.Use) Error!Language.Answer(Value) {
    const c = self(ctx);
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0) return .{ .failed = "There is no expression." };
    if (at) |f| _ = try e.select(f.thread, f.index);
    if (path_mod.find(e, a, at, trimmed)) |i| {
        return .{ .is = try c.show(e, a, trimmed, trimmed, i) };
    } else |err| switch (err) {
        error.OutOfMemory, error.BadText, error.EngineFailed => |x| return x,
        error.NotFound => return .{ .failed = try a.print("\"{s}\" is not known here.", .{trimmed}) },
        error.Unreadable => return .{ .failed = "It goes through memory that cannot be read." },
        error.NotAPath => {},
    }
    if (use == .hover) return .{ .failed = "Not an expression that names a value." };
    if (use != .typed and changes(trimmed)) return .{ .failed = "An expression that changes the program is not evaluated here." };
    const n = try e.evaluate(a, trimmed) orelse return .{ .failed = try a.print("\"{s}\" cannot be evaluated.", .{trimmed}) };
    return .{ .is = switch (n) {
        .float => |f| .{ .name = trimmed, .text = try a.print("{d}", .{f}), .type = "double" },
        .int => |v| .{ .name = trimmed, .text = try a.print("{d}", .{item.signed(v.value, v.size * 8)}) },
    } };
}

/// Whether the C++ expression `text` assigns to anything.
fn changes(text: []const u8) bool {
    if (std.mem.find(u8, text, "++") != null or std.mem.find(u8, text, "--") != null) return true;
    for (text, 0..) |c, i| {
        if (c != '=') continue;
        const before: u8 = if (i > 0) text[i - 1] else 0;
        const after: u8 = if (i + 1 < text.len) text[i + 1] else 0;
        if (after == '=' or before == '=' or before == '!') continue;
        // `<=` and `>=`, but not `<<=` and `>>=`
        if ((before == '<' or before == '>') and !(i > 1 and text[i - 2] == before)) continue;
        return true;
    }
    return false;
}

test changes {
    for ([_][]const u8{ "a == b", "a <= b && c >= d", "a != b" }) |s| try std.testing.expect(!changes(s));
    for ([_][]const u8{ "a = b", "a <<= 2", "a++", "a += 1" }) |s| try std.testing.expect(changes(s));
}

fn holds(ctx: *anyopaque, e: *Engine, a: Allocator, at: Language.At, condition: []const u8) Error!Language.Answer(bool) {
    const c = self(ctx);
    const text = std.mem.trim(u8, condition, " \t\r\n");
    if (changes(text)) return .{ .failed = "A condition that changes the program is not evaluated." };
    _ = try e.select(at.thread, at.index);
    if (try e.evaluate(a, text)) |n| return .{ .is = switch (n) {
        .int => |v| v.value != 0,
        .float => |f| f != 0,
    } };
    // names in a form the engine's evaluator does not take
    return switch (try evaluate(c, e, a, at, text, .watch)) {
        .is => |v| .{ .is = !std.mem.eql(u8, v.text, "0") and !std.mem.eql(u8, v.text, "false") and !std.mem.eql(u8, v.text, "0x0") },
        .failed => |why| .{ .failed = why },
    };
}

fn setChild(ctx: *anyopaque, e: *Engine, a: Allocator, reference: u32, name: []const u8, text: []const u8) Error!Language.Answer(Value) {
    const c = self(ctx);
    if (reference == 0 or reference > c.nodes.items.len) return .{ .failed = "The value is no longer known." };
    switch (c.nodes.items[reference - 1]) {
        .scope => |s| for (try e.variables(a, s.at.thread, s.at.index)) |v| {
            if (v.parameter == (s.kind == .arguments) and std.mem.eql(u8, v.name, name)) return c.set(e, a, s.at, name, name, .{ .place = v.place, .type = v.type }, text);
        },
        .value => |v| switch (e.shape(v.item.type)) {
            .structure => return c.setMember(e, a, v.item, v.path, name, text),
            .array => |r| {
                const n = std.fmt.parseInt(u32, std.mem.trim(u8, name, "[]"), 10) catch return .{ .failed = "There is no such element." };
                const size = e.typeInfo(u64, r.of, .TI_GET_LENGTH) orelse 0;
                if (n >= r.count) return .{ .failed = "There is no such element." };
                return c.set(e, a, null, name, try a.print("{s}{s}", .{ v.path, name }), v.item.part(n * size, r.of, null), text);
            },
            .pointer => |p| {
                const to: Item = .{ .place = .{ .memory = v.item.int(e, p.size) orelse 0 }, .type = p.to };
                if (e.shape(p.to) == .structure) return c.setMember(e, a, to, try a.print("(*{s})", .{v.path}), name, text);
                return c.set(e, a, null, name, name, to, text);
            },
            .base, .enumeration, .function, .unknown => {},
        },
    }
    return .{ .failed = try a.print("There is no \"{s}\" here.", .{name}) };
}

fn setMember(c: *C, e: *Engine, a: Allocator, of: Item, path: []const u8, name: []const u8, text: []const u8) Error!Language.Answer(Value) {
    for (try e.members(a, of.type)) |m| if (std.mem.eql(u8, m.name, name)) {
        return c.set(e, a, null, name, try a.print("{s}.{s}", .{ path, name }), of.part(m.offset, m.type, m.bits), text);
    };
    return .{ .failed = try a.print("There is no member \"{s}\".", .{name}) };
}

fn assign(ctx: *anyopaque, e: *Engine, a: Allocator, at: ?Language.At, path: []const u8, text: []const u8) Error!Language.Answer(Value) {
    const c = self(ctx);
    const i = path_mod.find(e, a, at, std.mem.trim(u8, path, " \t")) catch |err| switch (err) {
        error.OutOfMemory, error.BadText, error.EngineFailed => |x| return x,
        error.NotFound, error.NotAPath, error.Unreadable => return .{ .failed = try a.print("\"{s}\" names nothing that can be set.", .{path}) },
    };
    return c.set(e, a, at, path, path, i, text);
}

/// Gives `i` the value `text`, and tells the value it then has.
fn set(c: *C, e: *Engine, a: Allocator, at: ?Language.At, name: []const u8, path: []const u8, i: Item, text: []const u8) Error!Language.Answer(Value) {
    if (try write.set(e, a, at, i, std.mem.trim(u8, text, " \t"))) |why| return .{ .failed = why };
    // a register is read again
    if (at) |f| if (path_mod.find(e, a, f, path)) |now| {
        return .{ .is = try c.show(e, a, name, path, now) };
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadText, error.EngineFailed, error.NotFound, error.NotAPath, error.Unreadable => {},
    };
    return .{ .is = try c.show(e, a, name, path, i) };
}
