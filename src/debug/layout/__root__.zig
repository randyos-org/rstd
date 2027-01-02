//! A type's layout as data, and its hash, for two compilations to compare:
//! a program and a library that share memory made by Zig types (a library
//! loaded in place of an older one, say) may only do so while both lay the
//! types out alike, which Zig does not promise for a plain struct. The hash
//! takes the names, places and sizes of the fields, through what they hold
//! and point to. Not in it: the types' own names, which are numbered per
//! compilation for unnamed ones, defaults, and what a Zig function takes; a
//! C function's parameters and result are in it, as only it can be called
//! across two compilations.
//!
//! An error's number is given per compilation, so an error set's errors are
//! hashed with their numbers: a type that holds one is alike in two
//! compilations only where the numbers are. `anyerror` lists none, and what
//! an opaque pointer points to is not seen; neither may cross on the word of
//! this hash.

const std = @import("std");
const rstd = @import("rstd");
const Allocator = rstd.zigstd.Allocator;

/// One type: what it is by itself, and the types it holds or points to.
pub const Node = struct {
    kind: Kind,
    /// Of the type itself: bits and sign, an array's length, a pointer's
    /// sort, how a container is laid out.
    detail: u64 = 0,
    size: u64 = 0,
    alignment: u64 = 0,
    /// A container's fields, an enum's tags, an error set's errors.
    fields: []const Field = &.{},
    /// Held or pointed to without a field: an optional's, an array's and a
    /// pointer's child, a tag's type, a C function's result and parameters.
    children: []const *const Node = &.{},
};

pub const Kind = enum(u8) {
    other,
    bool,
    int,
    float,
    pointer,
    function,
    array,
    vector,
    optional,
    error_union,
    error_set,
    any_error,
    @"enum",
    @"struct",
    @"union",
    @"opaque",
};

pub const Field = struct {
    name: []const u8,
    /// A field's place in bits, a tag's value, an error's number.
    place: u64,
    type: ?*const Node = null,
};

/// The layout of `T`; one node per type, so that a type that points to
/// itself is a loop of nodes.
pub fn of(comptime T: type) *const Node {
    return &Described(T).node;
}

/// The hash of `T`'s layout and of all it reaches.
pub fn hash(gpa: Allocator, comptime T: type) Allocator.Error!u64 {
    return hashNodes(gpa, &.{of(T)});
}

/// Every type `roots` reach, each once, for a program that asks what its
/// types hold; the caller's to free.
pub fn reach(gpa: Allocator, roots: []const *const Node) Allocator.Error![]*const Node {
    var met: Met = .{};
    defer met.numbers.deinit(gpa);
    errdefer met.queue.deinit(gpa);
    for (roots) |root| _ = try met.number(gpa, root);
    var next: usize = 0;
    while (next < met.queue.items.len) : (next += 1) {
        const n = met.queue.items[next];
        for (n.fields) |f| if (f.type) |t| {
            _ = try met.number(gpa, t);
        };
        for (n.children) |c| _ = try met.number(gpa, c);
    }
    return met.queue.toOwnedSlice(gpa);
}

/// The hash of several types' layouts, in this order.
pub fn hashNodes(gpa: Allocator, roots: []const *const Node) Allocator.Error!u64 {
    var hasher: std.hash.Wyhash = .init(0);
    // a type is hashed where it is first met and named by its number after
    var met: Met = .{};
    defer met.numbers.deinit(gpa);
    defer met.queue.deinit(gpa);
    word(&hasher, roots.len);
    for (roots) |root| word(&hasher, try met.number(gpa, root));
    var next: usize = 0;
    while (next < met.queue.items.len) : (next += 1) {
        const n = met.queue.items[next];
        for ([_]u64{ @backingInt(n.kind), n.detail, n.size, n.alignment, n.fields.len, n.children.len }) |v| word(&hasher, v);
        for (n.fields) |f| {
            word(&hasher, f.name.len);
            hasher.update(f.name);
            word(&hasher, f.place);
            word(&hasher, if (f.type) |t| try met.number(gpa, t) else std.math.maxInt(u32));
        }
        for (n.children) |c| word(&hasher, try met.number(gpa, c));
    }
    return hasher.final();
}

fn word(hasher: *std.hash.Wyhash, v: u64) void {
    hasher.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, v)));
}

/// The types met, numbered in the order they were.
const Met = struct {
    numbers: std.AutoHashMapUnmanaged(*const Node, u32) = .empty,
    queue: std.ArrayList(*const Node) = .empty,

    fn number(met: *Met, gpa: Allocator, node: *const Node) Allocator.Error!u32 {
        const got = try met.numbers.getOrPut(gpa, node);
        if (!got.found_existing) {
            errdefer _ = met.numbers.remove(node);
            got.value_ptr.* = @intCast(met.queue.items.len);
            try met.queue.append(gpa, node);
        }
        return got.value_ptr.*;
    }
};

fn Described(comptime T: type) type {
    return struct {
        const node: Node = describe(T);
    };
}

fn describe(comptime T: type) Node {
    @setEvalBranchQuota(1_000_000);
    return switch (@typeInfo(T)) {
        .bool => .{ .kind = .bool, .size = @sizeOf(T), .alignment = @alignOf(T) },
        .int => |i| .{
            .kind = .int,
            .detail = @as(u64, i.bits) << 1 | @intFromBool(i.signedness == .signed),
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
        },
        .float => |f| .{ .kind = .float, .detail = f.bits, .size = @sizeOf(T), .alignment = @alignOf(T) },
        .pointer => |p| .{
            .kind = .pointer,
            .detail = @backingInt(p.size),
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .children = &.{of(p.child)},
        },
        .array => |a| .{
            .kind = .array,
            .detail = a.len,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .children = &.{of(a.child)},
        },
        .vector => |v| .{
            .kind = .vector,
            .detail = v.len,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .children = &.{of(v.child)},
        },
        .optional => |o| .{
            .kind = .optional,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .children = &.{of(o.child)},
        },
        .error_union => |e| .{
            .kind = .error_union,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .children = &.{ of(e.error_set), of(e.payload) },
        },
        .error_set => |e| if (e.error_names) |names| .{
            .kind = .error_set,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .fields = errors(names),
        } else .{ .kind = .any_error, .size = @sizeOf(T), .alignment = @alignOf(T) },
        .@"enum" => |e| .{
            .kind = .@"enum",
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .fields = tags(T, e.field_names),
            .children = &.{of(e.tag_type)},
        },
        .@"struct" => |s| .{
            .kind = .@"struct",
            .detail = @backingInt(s.layout),
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .fields = structFields(T, s),
        },
        .@"union" => |u| .{
            .kind = .@"union",
            .detail = @backingInt(u.layout),
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .fields = unionFields(u),
            .children = if (u.tag_type) |t| &.{of(t)} else &.{},
        },
        .@"fn" => |f| .{ .kind = .function, .children = if (f.attrs.@"callconv".eql(.c)) signature(f) else &.{} },
        .@"opaque" => .{ .kind = .@"opaque" },
        else => .{ .kind = .other },
    };
}

fn structFields(comptime T: type, comptime s: std.lang.Type.Struct) []const Field {
    comptime var out: []const Field = &.{};
    inline for (s.field_names, s.field_types, s.field_attrs) |n, F, attrs| {
        if (attrs.@"comptime") continue;
        out = out ++ &[_]Field{.{ .name = n, .place = @bitOffsetOf(T, n), .type = of(F) }};
    }
    return out;
}

fn signature(comptime f: std.lang.Type.Fn) []const *const Node {
    comptime var out: []const *const Node = &.{of(f.return_type.?)};
    inline for (f.param_types) |P| out = out ++ &[_]*const Node{of(P.?)};
    return out;
}

/// A union's fields share one place; their order gives the tag.
fn unionFields(comptime u: std.lang.Type.Union) []const Field {
    comptime var out: []const Field = &.{};
    inline for (u.field_names, u.field_types, 0..) |n, F, i|
        out = out ++ &[_]Field{.{ .name = n, .place = i, .type = of(F) }};
    return out;
}

fn tags(comptime T: type, comptime names: []const [:0]const u8) []const Field {
    comptime var out: []const Field = &.{};
    inline for (names) |n| {
        const v: i128 = @backingInt(@field(T, n));
        out = out ++ &[_]Field{.{ .name = n, .place = @truncate(@as(u128, @bitCast(v))) }};
    }
    return out;
}

fn errors(comptime names: []const [:0]const u8) []const Field {
    comptime var out: []const Field = &.{};
    inline for (names) |n| out = out ++ &[_]Field{.{ .name = n, .place = @intFromError(@field(anyerror, n)) }};
    return out;
}

test {
    _ = @import("_test/layout.zig");
}
