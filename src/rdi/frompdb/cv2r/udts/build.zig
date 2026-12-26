//! The UDTs: for each complete structure, class, union and enum type, its
//! members or values, and its container from its qualified name, which
//! leaves the type its unqualified name. Made over ranges of type indices
//! on several threads and joined in order. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "build UDTs"
//! and "join all UDTs") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const helpers = @import("../helpers.zig");
const context = @import("../context.zig");
const parallel = @import("../parallel.zig");
const leaves = @import("../types/leaves.zig");
const field_lists = @import("field_lists.zig");
const members = @import("members.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

const udts_chunk_cap = 4096;

const Stage = struct {
    c: *Context,
    out: []model.UdtChunkList,

    fn range(s: Stage, r: usize, lo: usize, hi: usize) Allocator.Error!void {
        const c = s.c;
        var walk: field_lists.Walk = .{};
        const filler: members.Filler = .{ .arena = c.arena, .udts = &s.out[r], .t = &c.types, .tpi = &c.p.tpi_leaf, .walk = &walk };
        for (lo..hi) |idx| {
            const itype: u32 = @intCast(idx);
            if (itype < c.types.itype_first) continue;
            const dst_type = c.types.ptrs[idx] orelse continue;
            const l = leaves.at(&c.p.tpi_leaf, itype) orelse continue;
            const n = leaves.named(l) orelse continue;
            if (l.kind == .alias or n.props & codeview.leaf.TypeProps.fwd_ref != 0) continue;
            const udt = dst_type.udt orelse blk: {
                const u = try filler.udts.push(c.arena, udts_chunk_cap);
                u.self_type = dst_type;
                dst_type.udt = u;
                break :blk u;
            };
            if (l.kind == .@"enum") try filler.enumVals(udt, n.field_itype) else try filler.members(udt, n.field_itype);
            if (n.name.len != 0) equipContainer(c, dst_type, udt, n.name);
        }
    }
};

/// "find container, given name's namespaces": the UDT's container is the
/// procedure scope, namespace or type its name's prefix names, and the
/// type keeps only the rest of its name.
fn equipContainer(c: *const Context, dst_type: *model.Type, udt: *model.Udt, udt_name: []const u8) void {
    const container: helpers.ContainerName = .of(udt_name);
    const node = c.namespaces.find(container.name) orelse return;
    if (node.scope) |scope| {
        udt.container_scope = scope;
    } else if (node.ns) |ns| {
        udt.container_namespace = ns;
    } else if (node.type) |ty| {
        udt.container_type = ty;
    }
    dst_type.name = udt_name[container.opl..];
}

/// Every UDT, in type index order, where types and UDTs are subsets.
pub fn build(c: *Context) Allocator.Error!model.UdtChunkList {
    var all: model.UdtChunkList = .{};
    if (!c.has(.types) or !c.has(.udts)) return all;
    const n = parallel.rangeCount(c.p.thread_count, c.types.itype_opl);
    const out = try c.arena.alloc(model.UdtChunkList, n);
    @memset(out, .{});
    try parallel.runRanges(c.p.thread_count, c.types.itype_opl, Stage{ .c = c, .out = out }, Stage.range);
    for (out) |*list| all.concatInPlace(list);
    return all;
}
