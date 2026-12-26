//! A symbol's container found from its qualified name: the type named by
//! the part before its last `::`, or the namespace of that name. Ported
//! from the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_convert`, the container lookups of symbols pass 2;
//! `cv2r_first_itype_from_name`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const pdb = @import("../../../../pdb/__root__.zig");
const model = @import("../../../make/model.zig");
const helpers = @import("../helpers.zig");
const context = @import("../context.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// The type made for the first TPI type named `name`, null for none.
pub fn typeFromName(c: *const Context, arena: Allocator, name: []const u8) Allocator.Error!?*model.Type {
    const leaf = &c.p.tpi_leaf;
    const itype = try pdb.firstItypeFromName(arena, &c.p.tpi_hash, leaf.stream, leaf.itype_first, name, false);
    return c.typeFromItype(itype);
}

/// The namespace made for `name`, null for none.
pub fn namespaceFromName(c: *const Context, name: []const u8) ?*model.Namespace {
    const n = c.namespaces.find(name) orelse return null;
    return n.ns;
}

/// A symbol's container and the name it goes by in it.
pub const Container = struct {
    type: ?*model.Type = null,
    scope: ?*model.Scope = null,
    namespace: ?*model.Namespace = null,
    /// The name without its container's part where the container is a
    /// type or a scope; a namespace keeps the whole name.
    name: []const u8,
};

/// The container of a symbol named `name`: the type its prefix names,
/// else `scope` where there is one, else the namespace its prefix names.
pub fn resolve(c: *const Context, arena: Allocator, name: []const u8, scope: ?*model.Scope) Allocator.Error!Container {
    const container_name: helpers.ContainerName = .of(name);
    var out: Container = .{ .name = name };
    if (container_name.name.len != 0) out.type = try typeFromName(c, arena, container_name.name);
    if (out.type == null) out.scope = scope;
    if (out.type == null and out.scope == null) {
        out.namespace = namespaceFromName(c, container_name.name);
        return out;
    }
    out.name = name[container_name.opl..];
    return out;
}
