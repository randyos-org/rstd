//! How a program's values are shown, looked up and set: what an `Adapter`
//! asks for everything of its scopes, variables and expressions, so that a
//! language with descriptors and names of its own is a layer over the
//! engine, not a change to it. `c.Language` is C's and C++'s, for any
//! program whose symbols have ordinary types.
//!
//! A layer gives out references for what has children; they hold until
//! `resumed`. Every string and slice it returns is in the `a` it was given.

const std = @import("std");
const Engine = @import("Engine.zig");

const Allocator = std.mem.Allocator;
const Language = @This();

ctx: *anyopaque,
vtable: *const VTable,

pub const Error = Engine.Error;

pub const Value = struct {
    name: []const u8 = "",
    text: []const u8,
    type: []const u8 = "",
    /// An expression `evaluate` takes for it; empty for none.
    path: []const u8 = "",
    /// What `children` takes for its children; 0 where it has none. Under
    /// `max_reference`.
    reference: u32 = 0,
    /// How many of its children have names, and how many are elements.
    named: u32 = 0,
    indexed: u32 = 0,
    /// Where it is, or for a pointer where it points.
    address: ?u64 = null,
};

/// References from here on are the adapter's own.
pub const max_reference = 1 << 28;

pub const ScopeKind = enum { arguments, locals };

pub const Scope = struct { name: []const u8, kind: ScopeKind, reference: u32 };

/// A frame, by the engine's thread and the frame's place in its stack.
pub const At = struct { thread: u32, index: u32 };

/// What an expression is evaluated for. One in a `hover` or a `watch` or a
/// breakpoint's changes nothing in the program.
pub const Use = enum { hover, watch, typed };

/// The children wanted: `count` of those after `start`, 0 for all.
pub const Range = struct { start: u32 = 0, count: u32 = 0 };

/// What was asked, or why there is none, for the user to read.
pub fn Answer(comptime T: type) type {
    return union(enum) { is: T, failed: []const u8 };
}

pub const VTable = struct {
    scopes: *const fn (*anyopaque, *Engine, Allocator, At) Error![]const Scope,
    children: *const fn (*anyopaque, *Engine, Allocator, u32, Range) Error![]const Value,
    /// The expression's value; `at` is null where no frame is chosen.
    evaluate: *const fn (*anyopaque, *Engine, Allocator, ?At, []const u8, Use) Error!Answer(Value),
    /// The child of a name among those of a reference, given a new value.
    setChild: *const fn (*anyopaque, *Engine, Allocator, u32, []const u8, []const u8) Error!Answer(Value),
    /// What an expression names, given a new value.
    assign: *const fn (*anyopaque, *Engine, Allocator, ?At, []const u8, []const u8) Error!Answer(Value),
    /// Whether a breakpoint's condition holds.
    holds: *const fn (*anyopaque, *Engine, Allocator, At, []const u8) Error!Answer(bool),
    /// A function's name as the language writes it, from the symbols'.
    functionName: *const fn (*anyopaque, Allocator, []const u8) Allocator.Error![]const u8 = &sameName,
    /// The program goes on: what was read of it holds no longer.
    resumed: *const fn (*anyopaque) void,
};

fn sameName(_: *anyopaque, _: Allocator, name: []const u8) Allocator.Error![]const u8 {
    return name;
}

pub fn scopes(l: Language, e: *Engine, a: Allocator, at: At) Error![]const Scope {
    return l.vtable.scopes(l.ctx, e, a, at);
}

pub fn children(l: Language, e: *Engine, a: Allocator, reference: u32, range: Range) Error![]const Value {
    return l.vtable.children(l.ctx, e, a, reference, range);
}

pub fn evaluate(l: Language, e: *Engine, a: Allocator, at: ?At, text: []const u8, use: Use) Error!Answer(Value) {
    return l.vtable.evaluate(l.ctx, e, a, at, text, use);
}

pub fn setChild(l: Language, e: *Engine, a: Allocator, reference: u32, name: []const u8, text: []const u8) Error!Answer(Value) {
    return l.vtable.setChild(l.ctx, e, a, reference, name, text);
}

pub fn assign(l: Language, e: *Engine, a: Allocator, at: ?At, path: []const u8, text: []const u8) Error!Answer(Value) {
    return l.vtable.assign(l.ctx, e, a, at, path, text);
}

pub fn holds(l: Language, e: *Engine, a: Allocator, at: At, condition: []const u8) Error!Answer(bool) {
    return l.vtable.holds(l.ctx, e, a, at, condition);
}

pub fn functionName(l: Language, a: Allocator, name: []const u8) Allocator.Error![]const u8 {
    return l.vtable.functionName(l.ctx, a, name);
}

pub fn resumed(l: Language) void {
    l.vtable.resumed(l.ctx);
}
