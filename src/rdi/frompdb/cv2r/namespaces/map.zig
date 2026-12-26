//! The namespaces the types' and symbols' qualified names imply, each
//! once, with what each turned out to be: a procedure's scope, a type, or
//! a namespace of its own. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.h` (`CV2R_NamespaceNode`) and
//! `rdi_from_codeview.c` (`cv2r_convert`: `all_namespace_slots`,
//! `cv2r_namespace_node_is_before`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const model = @import("../../../make/model.zig");

const Allocator = std.mem.Allocator;

/// `CV2R_NamespaceNode`.
pub const Node = struct {
    string: []const u8,
    /// Set from several threads, by `markScope`.
    corresponds_to_scope: bool = false,
    scope: ?*model.Scope = null,
    type: ?*model.Type = null,
    ns: ?*model.Namespace = null,
};

/// `u64_hash_from_str8`: XXH3 with the seed 5381.
pub fn hash(string: []const u8) u64 {
    return std.hash.XxHash3.hash(5381, string);
}

/// The reference keeps the nodes in `slot_count` hash slots and makes the
/// namespaces slot by slot, each sorted by name; here the nodes are found
/// by name and sorted the same way when the namespaces are made.
pub const Map = struct {
    nodes: std.StringHashMapUnmanaged(*Node) = .empty,
    slot_count: u64 = 1,

    pub fn find(m: *const Map, string: []const u8) ?*Node {
        return m.nodes.get(string);
    }

    /// A node for `string` unless one is there.
    pub fn add(m: *Map, arena: Allocator, string: []const u8) Allocator.Error!void {
        const gop = try m.nodes.getOrPut(arena, string);
        if (gop.found_existing) return;
        const node = try arena.create(Node);
        node.* = .{ .string = string };
        gop.value_ptr.* = node;
    }

    /// Every node, in the order the reference makes namespaces in: by hash
    /// slot, then by name.
    pub fn ordered(m: *const Map, arena: Allocator) Allocator.Error![]*Node {
        const out = try arena.alloc(*Node, m.nodes.count());
        var it = m.nodes.valueIterator();
        var i: usize = 0;
        while (it.next()) |n| : (i += 1) out[i] = n.*;
        std.mem.sort(*Node, out, m.slot_count, isBefore);
        return out;
    }

    fn isBefore(slot_count: u64, a: *Node, b: *Node) bool {
        const sa = hash(a.string) % slot_count;
        const sb = hash(b.string) % slot_count;
        if (sa != sb) return sa < sb;
        return std.mem.order(u8, a.string, b.string) == .lt;
    }
};

/// Marks the node named `string`, if any, as a procedure's name.
pub fn markScope(m: *const Map, string: []const u8) void {
    if (m.find(string)) |n| @atomicStore(bool, &n.corresponds_to_scope, true, .monotonic);
}

/// A procedure's root scope whose name is a namespace's
/// (`ScopeNamespaceNode`).
pub const ScopeNamespace = struct {
    string: []const u8,
    scope: *model.Scope,
};
