//! Types pass 1: where a forward reference to a structure, class, union
//! or enum resolves, so that later passes use the complete type. Ported
//! from the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_convert`, "types pass 1: produce type forward resolution map")
//! at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const pdb = @import("../../../../pdb/__root__.zig");
const codeview = @import("../../../../codeview/__root__.zig");
const context = @import("../context.zig");
const parallel = @import("../parallel.zig");
const leaves = @import("leaves.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// Fills `c.types.fwd_map`, one type index per piece.
pub fn fill(c: *Context) Allocator.Error!void {
    try parallel.run(c.p.thread_count, c.types.itype_opl, c, each);
}

fn each(c: *Context, idx: usize) Allocator.Error!void {
    const itype: u32 = @intCast(idx);
    const tpi = &c.p.tpi_leaf;
    if (itype < c.types.itype_first) return;
    const l = leaves.at(tpi, itype) orelse return;
    switch (l.kind) {
        .class, .structure, .class2, .struct2, .@"union", .@"enum" => {},
        else => return,
    }
    const n = leaves.named(l) orelse return;
    if (n.props & codeview.leaf.TypeProps.fwd_ref == 0) return;
    const by = leaves.lookupName(n);
    const fwd = try pdb.firstItypeFromName(c.arena, &c.p.tpi_hash, tpi.stream, tpi.itype_first, by.name, by.unique);
    if (fwd != 0 and fwd < tpi.itype_opl) c.types.fwd_map[itype] = fwd;
}
