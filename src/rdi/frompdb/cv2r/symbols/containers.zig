//! A symbol's container found from its qualified name: the type named by
//! the part before its last `::`. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the container
//! lookups of symbols pass 2; `cv2r_first_itype_from_name`) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const pdb = @import("../../../../pdb/__root__.zig");
const model = @import("../../../make/model.zig");
const context = @import("../context.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// The type made for the first TPI type named `name`, null for none.
pub fn typeFromName(c: *const Context, arena: Allocator, name: []const u8) Allocator.Error!?*model.Type {
    const leaf = &c.p.tpi_leaf;
    const itype = try pdb.firstItypeFromName(arena, &c.p.tpi_hash, leaf.stream, leaf.itype_first, name, false);
    return c.typeFromItype(itype);
}
