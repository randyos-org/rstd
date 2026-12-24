//! Where a named entry is declared: its container, its qualified name, and
//! the namespaces, each made once however many units reopen it.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const model = @import("../make/model.zig");
const context = @import("context.zig");

const TAG = std.dwarf.TAG;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Ref = dwarf.File.Ref;

/// Entries in entries are followed no further than this.
const max_depth = 64;

const Key = struct { parent: ?*model.Namespace, name: u64 };

pub const Namespaces = struct {
    list: model.NamespaceChunkList = .{},
    by_name: std.AutoHashMapUnmanaged(Key, *model.Namespace) = .empty,
};

/// The entry `r` is declared in: its declaration's parent, for the
/// definition of a member stands outside its type.
pub fn declaredIn(f: *const dwarf.File, r: Ref) ?Ref {
    var at = r;
    for (0..8) |_| at = f.origin(at) orelse break;
    return f.parent(at);
}

pub fn isRecord(tag: u64) bool {
    return switch (tag) {
        TAG.structure_type, TAG.class_type, TAG.union_type, TAG.interface_type => true,
        else => false,
    };
}

/// The namespace of a namespace's entry, made where it is new.
pub fn namespaceOf(c: *Context, r: Ref) Allocator.Error!*model.Namespace {
    var chain: [max_depth]Ref = undefined;
    var n: usize = 0;
    var at: ?Ref = r;
    while (at) |a| : (at = declaredIn(c.f, a)) {
        if (n == chain.len or !isNamespace(c.f.tag(a))) break;
        chain[n] = a;
        n += 1;
    }
    var ns = try single(c, null, chain[n - 1]);
    while (n > 1) {
        n -= 1;
        ns = try single(c, ns, chain[n - 1]);
    }
    return ns;
}

fn single(c: *Context, parent: ?*model.Namespace, r: Ref) Allocator.Error!*model.Namespace {
    const name = nameOf(c.f, r);
    const gop = try c.namespaces.by_name.getOrPut(c.arena, .{ .parent = parent, .name = std.hash.Wyhash.hash(0, name) });
    if (!gop.found_existing) {
        const ns = try c.namespaces.list.push(c.arena, 64);
        ns.name = name;
        ns.parent_namespace = parent;
        gop.value_ptr.* = ns;
    }
    return gop.value_ptr.*;
}

pub fn isNamespace(tag: u64) bool {
    return tag == TAG.namespace or tag == TAG.module;
}

fn nameOf(f: *const dwarf.File, r: Ref) []const u8 {
    const name = f.name(r);
    return if (name.len == 0 and isNamespace(f.tag(r))) "(anonymous namespace)" else name;
}

/// The names of what `r` is declared in and its own, joined by `::`.
/// Entries without a name do not show.
pub fn qualified(c: *const Context, r: Ref) Allocator.Error![]const u8 {
    var parts: [max_depth][]const u8 = undefined;
    var n: usize = 0;
    var at: ?Ref = r;
    while (at) |a| : (at = declaredIn(c.f, a)) {
        const tag = c.f.tag(a);
        const shown = a.eql(r) or isNamespace(tag) or isRecord(tag) or tag == TAG.subprogram;
        if (!shown) continue;
        const name = nameOf(c.f, a);
        if (name.len == 0) continue;
        if (n == parts.len) break;
        n += 1;
        parts[parts.len - n] = name;
    }
    if (n == 1) return parts[parts.len - 1];
    return std.mem.join(c.arena, "::", parts[parts.len - n ..]);
}
