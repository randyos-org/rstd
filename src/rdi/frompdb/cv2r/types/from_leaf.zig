//! The type of a TPI leaf: modifiers, pointers, procedures, methods,
//! bitfields, arrays, and the record, alias and enum types without their
//! members. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "types pass 4":
//! "build non-basic type") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../../../../bytes.zig");
const codeview = @import("../../../../codeview/__root__.zig");
const types = @import("../../../types.zig");
const model = @import("../../../make/model.zig");
const params = @import("../params.zig");
const leaves = @import("leaves.zig");
const table = @import("table.zig");

const Allocator = std.mem.Allocator;
const leaf = codeview.leaf;
const TypeProps = leaf.TypeProps;

/// What making a leaf's type takes.
pub const Maker = struct {
    arena: Allocator,
    list: *model.TypeChunkList,
    t: *const table.Table,
    tpi: *const params.LeafStream,
    addr_size: u32,

    fn push(m: Maker) Allocator.Error!*model.Type {
        return m.list.push(m.arena, m.t.itype_opl);
    }

    /// The type of `l`, null for a kind with none or a leaf too short.
    pub fn fromLeaf(m: Maker, l: leaves.Leaf) Allocator.Error!?*model.Type {
        return switch (l.kind) {
            .modifier => m.modifier(bytes.readAt(leaf.Modifier, l.data, 0) orelse return null),
            .pointer => m.pointer(bytes.readAt(leaf.Pointer, l.data, 0) orelse return null),
            .procedure => m.procedure(bytes.readAt(leaf.Procedure, l.data, 0) orelse return null),
            .mfunction => m.mfunction(bytes.readAt(leaf.MFunction, l.data, 0) orelse return null),
            .bitfield => m.bitfield(bytes.readAt(leaf.BitField, l.data, 0) orelse return null),
            .array => m.array(l),
            .class, .structure, .class2, .struct2, .@"union", .@"enum", .alias => m.named(l),
            else => null,
        };
    }

    fn modifier(m: Maker, lf: leaf.Modifier) Allocator.Error!?*model.Type {
        var flags: u32 = 0;
        if (lf.flags & leaf.ModifierFlags.@"const" != 0) flags |= types.TypeModifierFlags.@"const";
        if (lf.flags & leaf.ModifierFlags.@"volatile" != 0) flags |= types.TypeModifierFlags.@"volatile";
        if (flags == 0) return m.t.fromItype(lf.itype);
        const ty = try m.push();
        ty.kind = .modifier;
        ty.flags = flags;
        ty.direct_type = m.t.fromItype(lf.itype);
        ty.byte_size = if (ty.direct_type) |d| d.byte_size else 0;
        return ty;
    }

    fn pointer(m: Maker, lf: leaf.Pointer) Allocator.Error!?*model.Type {
        const attribs = leaf.PointerAttribs;
        const direct_type = m.t.fromItype(lf.itype);
        const mode = attribs.mode(lf.attribs);
        var modifier_flags: u32 = 0;
        if (lf.attribs & attribs.@"const" != 0) modifier_flags |= types.TypeModifierFlags.@"const";
        if (lf.attribs & attribs.@"volatile" != 0) modifier_flags |= types.TypeModifierFlags.@"volatile";
        if (lf.attribs & attribs.restricted != 0) modifier_flags |= types.TypeModifierFlags.restrict;
        var kind: types.TypeKind = .ptr;
        if (lf.attribs & attribs.lref != 0) {
            kind = .lref;
        } else if (lf.attribs & attribs.rref != 0) {
            kind = .rref;
        }
        if (mode == .lref) {
            kind = .lref;
        } else if (mode == .rref) {
            kind = .rref;
        }
        if (modifier_flags != 0) {
            const pointer_type = try m.push();
            const ty = try m.push();
            ty.kind = .modifier;
            ty.flags = modifier_flags;
            ty.direct_type = pointer_type;
            ty.byte_size = m.addr_size;
            pointer_type.kind = kind;
            pointer_type.byte_size = m.addr_size;
            pointer_type.direct_type = direct_type;
            return ty;
        }
        const ty = try m.push();
        ty.kind = kind;
        ty.byte_size = m.addr_size;
        ty.direct_type = direct_type;
        return ty;
    }

    /// A procedure's parameters are its non-zero argument types.
    fn procedure(m: Maker, lf: leaf.Procedure) Allocator.Error!?*model.Type {
        const ty = try m.push();
        ty.kind = .function;
        ty.byte_size = m.addr_size;
        ty.direct_type = m.t.fromItype(lf.ret_itype);
        const args = leaves.argList(m.tpi, lf.arg_itype) orelse return ty;
        var nonzero: u32 = 0;
        for (0..args.count) |i| {
            if (args.get(@intCast(i)) != 0) nonzero += 1;
        }
        const param_types = try m.arena.alloc(?*model.Type, nonzero);
        var dst: usize = 0;
        for (0..args.count) |i| {
            const itype = args.get(@intCast(i));
            if (itype == 0) continue;
            param_types[dst] = m.t.fromItype(itype);
            dst += 1;
        }
        ty.count = nonzero;
        ty.param_types = param_types;
        return ty;
    }

    /// A method with a `this` type takes it as its first parameter.
    fn mfunction(m: Maker, lf: leaf.MFunction) Allocator.Error!?*model.Type {
        const ty = try m.push();
        ty.kind = if (lf.this_itype != 0) .method else .function;
        ty.byte_size = m.addr_size;
        ty.direct_type = m.t.fromItype(lf.ret_itype);
        const args = leaves.argList(m.tpi, lf.arg_itype) orelse return ty;
        const extras: u32 = if (lf.this_itype != 0) 1 else 0;
        const param_types = try m.arena.alloc(?*model.Type, @as(usize, args.count) + extras);
        for (0..args.count) |i| param_types[i + extras] = m.t.fromItype(args.get(@intCast(i)));
        if (lf.this_itype != 0) param_types[0] = m.t.fromItype(lf.this_itype);
        ty.count = args.count + extras;
        ty.param_types = param_types;
        return ty;
    }

    fn bitfield(m: Maker, lf: leaf.BitField) Allocator.Error!?*model.Type {
        const direct_type = m.t.fromItype(lf.itype);
        const ty = try m.push();
        ty.kind = .bitfield;
        ty.off = lf.pos;
        ty.count = lf.len;
        ty.byte_size = if (direct_type) |d| d.byte_size else 0;
        ty.direct_type = direct_type;
        return ty;
    }

    /// An array's size numeric is its size in bytes.
    fn array(m: Maker, l: leaves.Leaf) Allocator.Error!?*model.Type {
        const lf = bytes.readAt(leaf.Array, l.data, 0) orelse return null;
        const direct_type = m.t.fromItype(lf.entry_itype);
        const full_size = codeview.readNumeric(l.data, @sizeOf(leaf.Array)).toU64();
        const ty = try m.push();
        ty.kind = .array;
        ty.direct_type = direct_type;
        ty.byte_size = @truncate(full_size);
        ty.count = if (direct_type) |d| (if (d.byte_size != 0) ty.byte_size / d.byte_size else 0) else 0;
        return ty;
    }

    /// Records, aliases and enums; a forward reference is an incomplete
    /// type with only its name.
    fn named(m: Maker, l: leaves.Leaf) Allocator.Error!?*model.Type {
        const n = leaves.named(l) orelse return null;
        const fwd_ref = n.props & TypeProps.fwd_ref != 0;
        const ty = try m.push();
        ty.name = n.name;
        switch (l.kind) {
            .alias => {
                ty.kind = .alias;
                ty.direct_type = m.t.fromItype(n.itype);
                if (ty.direct_type) |d| ty.byte_size = d.byte_size;
            },
            .@"enum" => if (fwd_ref) {
                ty.kind = .incomplete_enum;
            } else {
                const direct_type = m.t.fromItype(n.itype);
                ty.kind = .@"enum";
                ty.direct_type = direct_type;
                ty.byte_size = if (direct_type) |d| d.byte_size else 0;
            },
            .@"union" => if (fwd_ref) {
                ty.kind = .incomplete_union;
            } else {
                ty.kind = .@"union";
                ty.byte_size = @truncate(n.size.toU64());
            },
            .class, .class2 => if (fwd_ref) {
                ty.kind = .incomplete_class;
            } else {
                ty.kind = .class;
                ty.byte_size = @truncate(n.size.toU64());
            },
            else => if (fwd_ref) {
                ty.kind = .incomplete_struct;
            } else {
                ty.kind = .@"struct";
                ty.byte_size = @truncate(n.size.toU64());
            },
        }
        return ty;
    }
};
