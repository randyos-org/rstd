//! The types made for a TPI: per type index, the index a forward
//! reference resolves to, the chain of indices to make first, and the type
//! made. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`: `itype_fwd_map`,
//! `itype_chains`, `itype_type_ptrs`, `basic_type_ptrs`, and the macros
//! `p2r_type_ptr_from_itype` and `p2r_builtin_type_ptr_from_kind`) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const types = @import("../../../types.zig");
const model = @import("../../../make/model.zig");

const Allocator = std.mem.Allocator;
const TypeKind = types.TypeKind;

const first_built_in = @backingInt(TypeKind.first_built_in);
const last_built_in = @backingInt(TypeKind.last_built_in);

pub const Table = struct {
    itype_first: u32 = 0,
    itype_opl: u32 = 0,
    /// Per type index, the one it resolves to, 0 for itself.
    fwd_map: []u32 = &.{},
    /// Per type index, the indices to make for it, deepest first and itself
    /// last.
    chains: [][]const u32 = &.{},
    /// Per type index, the type made, null for none.
    ptrs: []?*model.Type = &.{},
    /// The built-in types, by kind from `TypeKind.first_built_in`.
    basic_ptrs: []?*model.Type = &.{},

    pub fn init(arena: Allocator, itype_first: u32, itype_opl: u32) Allocator.Error!Table {
        const t: Table = .{
            .itype_first = itype_first,
            .itype_opl = itype_opl,
            .fwd_map = try arena.alloc(u32, itype_opl),
            .chains = try arena.alloc([]const u32, itype_opl),
            .ptrs = try arena.alloc(?*model.Type, itype_opl),
            .basic_ptrs = try arena.alloc(?*model.Type, last_built_in - first_built_in + 1),
        };
        @memset(t.fwd_map, 0);
        @memset(t.chains, &.{});
        @memset(t.ptrs, null);
        @memset(t.basic_ptrs, null);
        return t;
    }

    /// The index `itype` resolves to; it must be below `itype_opl`.
    pub fn fwd(t: *const Table, itype: u32) u32 {
        const f = t.fwd_map[itype];
        return if (f != 0) f else itype;
    }

    /// `p2r_type_ptr_from_itype`: the type made for `itype` or what it
    /// resolves to, null for none.
    pub fn fromItype(t: *const Table, itype: u32) ?*model.Type {
        if (itype >= t.itype_opl) return null;
        return t.ptrs[t.fwd(itype)];
    }

    /// `p2r_builtin_type_ptr_from_kind`: the built-in type of `kind`, null
    /// for another kind.
    pub fn builtIn(t: *const Table, kind: TypeKind) ?*model.Type {
        if (!kind.isBuiltIn() or t.basic_ptrs.len == 0) return null;
        return t.basic_ptrs[@backingInt(kind) - first_built_in];
    }
};
