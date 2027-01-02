//! The layout hash: the same for types laid out alike, another for a field
//! added, moved, renamed or changed anywhere the type reaches.

const std = @import("std");
const rstd = @import("rstd");
const layout = rstd.debug.layout;
const zigstd = rstd.zigstd;

const gpa = std.testing.allocator;

const Mode = enum { a, b };
const List = struct { next: ?*List, value: u32, mode: Mode };

/// Types as another compilation has them: the same but for what `change` says.
fn Other(comptime change: enum { none, tag, field, deep }) type {
    const OtherMode = switch (change) {
        .tag => enum { b, a },
        else => enum { a, b },
    };
    return switch (change) {
        .none, .tag => struct { next: ?*@This(), value: u32, mode: OtherMode },
        .field => struct { next: ?*@This(), values: u32, mode: OtherMode },
        .deep => struct { next: ?*@This(), value: i32, mode: OtherMode },
    };
}

fn Holder(comptime T: type) type {
    return struct { items: []const T, name: []const u8, last: union(enum) { none, item: *T } };
}

test "the same layout hashes alike under another name" {
    const want = try layout.hash(gpa, Holder(List));
    try zigstd.testExpectEqual(want, try layout.hash(gpa, Holder(Other(.none))));
    inline for (.{ .tag, .field, .deep }) |change|
        try zigstd.testExpectTrue(want != try layout.hash(gpa, Holder(Other(change))));
}

test "a type that points to itself is a loop of nodes" {
    const node = layout.of(List);
    try zigstd.testExpectEqual(@as(usize, 3), node.fields.len);
    const optional = node.fields[0].type.?;
    try zigstd.testExpectEqual(layout.Kind.optional, optional.kind);
    try zigstd.testExpectTrue(optional.children[0].children[0] == node);
}

test "order, length, kind and the roots' number count" {
    const hash = layout.hash;
    try zigstd.testExpectTrue(try hash(gpa, extern struct { a: u32, b: u32 }) != try hash(gpa, extern struct { b: u32, a: u32 }));
    try zigstd.testExpectTrue(try hash(gpa, [3]u8) != try hash(gpa, [4]u8));
    try zigstd.testExpectTrue(try hash(gpa, u32) != try hash(gpa, i32));
    try zigstd.testExpectTrue(try hash(gpa, *u32) != try hash(gpa, []u32));
    try zigstd.testExpectTrue(try hash(gpa, error{First}!u8) != try hash(gpa, error{Second}!u8));
    const u = layout.of(u32);
    try zigstd.testExpectTrue(try layout.hashNodes(gpa, &.{u}) != try layout.hashNodes(gpa, &.{ u, u }));
}

test "a C function's parameters and result count, a Zig function's do not" {
    const hash = layout.hash;
    try zigstd.testExpectTrue(try hash(gpa, *const fn (u32) callconv(.c) u8) != try hash(gpa, *const fn (i32) callconv(.c) u8));
    try zigstd.testExpectTrue(try hash(gpa, *const fn (u32) callconv(.c) u8) != try hash(gpa, *const fn (u32) callconv(.c) i8));
    try zigstd.testExpectEqual(try hash(gpa, *const fn (u32) u8), try hash(gpa, *const fn (i32) error{Failed}!u8));
}

test "reach gives each type once" {
    const nodes = try layout.reach(gpa, &.{layout.of(Holder(List))});
    defer gpa.free(nodes);
    for (nodes, 0..) |n, i| try zigstd.testExpectTrue(std.mem.findScalar(*const layout.Node, nodes[i + 1 ..], n) == null);
    try zigstd.testExpectTrue(std.mem.findScalar(*const layout.Node, nodes, layout.of(Mode)) != null);
}

test "std's types and what cannot be looked into" {
    const Mixed = struct {
        list: std.ArrayList(u8),
        map: std.StringHashMapUnmanaged(*anyopaque),
        gpa: std.mem.Allocator,
        call: *const fn (*anyopaque) void,
        failure: ?anyerror,
        bits: packed struct(u8) { low: u3, high: u5 },
        wide: @Vector(4, f32),
        comptime fixed: u8 = 3,
    };
    const node = layout.of(Mixed);
    try zigstd.testExpectEqual(@as(usize, 7), node.fields.len);
    try zigstd.testExpectEqual(@as(u64, 3), node.fields[5].type.?.fields[1].place);
    try zigstd.testExpectEqual(layout.Kind.function, node.fields[3].type.?.children[0].kind);
    try zigstd.testExpectEqual(try layout.hash(gpa, Mixed), try layout.hash(gpa, Mixed));
}
