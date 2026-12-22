//! The namespaces made from the nodes: each node's type where a type has
//! its name, a namespace for each node that is neither a procedure's scope
//! nor a type, and, once the symbols are made, each node's scope and each
//! namespace's container. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "upgrade
//! namespace nodes with type info", "build namespaces, that are not
//! scopes, nor types", "upgrade namespace nodes with scopes info" and
//! "upgrade namespaces with container info") at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");
const pdb = @import("../../../../pdb/__root__.zig");
const model = @import("../../../make/model.zig");
const helpers = @import("../helpers.zig");
const context = @import("../context.zig");
const parallel = @import("../parallel.zig");
const map = @import("map.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

const TypeStage = struct {
    c: *const Context,
    nodes: []*map.Node,

    fn each(s: TypeStage, i: usize) Allocator.Error!void {
        const tpi = &s.c.p.tpi_leaf;
        const n = s.nodes[i];
        const itype = try pdb.firstItypeFromName(s.c.arena, &s.c.p.tpi_hash, tpi.stream, tpi.itype_first, n.string, false);
        if (itype != 0) n.type = s.c.types.fromItype(itype);
    }
};

/// Each node's type, then a namespace for each node that is neither a
/// procedure's name nor a type, in the reference's order.
pub fn build(c: *Context) Allocator.Error!model.NamespaceChunkList {
    const nodes = try c.namespaces.ordered(c.arena);
    try parallel.run(c.p.thread_count, nodes.len, TypeStage{ .c = c, .nodes = nodes }, TypeStage.each);
    var list: model.NamespaceChunkList = .{};
    for (nodes) |n| {
        if (n.corresponds_to_scope or n.scope != null or n.type != null) continue;
        const ns = try list.push(c.arena, 32);
        ns.name = n.string;
        n.ns = ns;
    }
    return list;
}

/// "upgrade namespace nodes with scopes info": each node gets the scope of
/// the last procedure named as it is. The reference gives the scope to
/// every node in the name's hash slot, whatever their names; here only to
/// the node of that name.
pub fn upgradeWithScopes(c: *Context) void {
    for (c.unit_scope_namespaces) |list| {
        for (list.items) |sn| {
            if (c.namespaces.find(sn.string)) |n| n.scope = sn.scope;
        }
    }
}

/// "upgrade namespaces with container info; trim off container names".
pub fn upgradeWithContainers(c: *const Context, list: *model.NamespaceChunkList) void {
    var it = list.first;
    while (it) |chunk| : (it = chunk.next) {
        for (chunk.items()) |*ns| {
            const container: helpers.ContainerName = .of(ns.name);
            if (container.name.len == 0) continue;
            if (c.namespaces.find(container.name)) |n| {
                ns.parent_scope = n.scope;
                ns.parent_type = n.type;
                ns.parent_namespace = n.ns;
            }
            ns.name = ns.name[container.opl..];
        }
    }
}
