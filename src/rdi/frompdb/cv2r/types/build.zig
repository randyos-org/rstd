//! Types pass 4: every type of the TPI, made on one thread in the order of
//! each type index's chain, so that a type comes after those it refers to.
//! Ported from the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_convert`, "types pass 4: construct all types from TPI") at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const model = @import("../../../make/model.zig");
const context = @import("../context.zig");
const leaves = @import("leaves.zig");
const basics = @import("basics.zig");
const from_leaf = @import("from_leaf.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// The types, before the typedefs the symbols add; with the built-in
/// types and their aliases first.
pub fn build(c: *Context) Allocator.Error!model.TypeChunkList {
    var list: model.TypeChunkList = .{};
    const t = &c.types;
    const tpi = &c.p.tpi_leaf;
    const addr_size = c.arch.addrSize();
    try basics.pushBuiltIns(c.arena, &list, t);
    try basics.pushAliases(c.arena, &list, t, c.arch, tpi.itype_opl);
    const maker: from_leaf.Maker = .{ .arena = c.arena, .list = &list, .t = t, .tpi = tpi, .addr_size = addr_size };
    var root: u32 = 0;
    while (root < t.itype_opl) : (root += 1) {
        // a forward reference's slot stays empty: what it resolves to is
        // used in its place
        if (t.fwd_map[root] != 0) continue;
        for (t.chains[root]) |chain_itype| {
            const itype = if (root != chain_itype and chain_itype < t.itype_opl and t.fwd_map[chain_itype] != 0) t.fwd_map[chain_itype] else chain_itype;
            if (itype >= t.itype_opl or t.ptrs[itype] != null) continue;
            if (itype < tpi.itype_first) {
                t.ptrs[itype] = try basics.fromBasicItype(c.arena, &list, t, itype, addr_size);
                continue;
            }
            const l = leaves.at(tpi, itype) orelse continue;
            t.ptrs[itype] = try maker.fromLeaf(l);
        }
    }
    return list;
}
