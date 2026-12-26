//! What the stages of the CodeView conversion share once the parameters
//! are unpacked: the subsets to make, the architecture, the link names,
//! each unit's C13 info, the source files, the types and the namespaces.
//! Ported from the locals of the RAD Debugger's `cv2r_convert`
//! (`rdi_from_codeview/rdi_from_codeview.c`) at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");
const format = @import("../../format.zig");
const model = @import("../../make/model.zig");
const params = @import("params.zig");
const link_names = @import("link_names.zig");
const c13_info = @import("c13_info.zig");
const src_files = @import("src_files.zig");
const table = @import("types/table.zig");
const ns_map = @import("namespaces/map.zig");
const parts = @import("symbols/parts.zig");

const Allocator = std.mem.Allocator;
const Subset = model.Subset;

pub const Context = struct {
    /// Everything made is allocated here; it must be safe to use from
    /// several threads when `p.thread_count` is more than one.
    arena: Allocator,
    p: *const params.ConvertParams,
    arch: format.Arch = .null,
    make_procedures: bool = false,
    make_global_vars: bool = false,
    make_thread_vars: bool = false,
    link_names: link_names.Map = .{},
    c13_infos: []c13_info.C13Info = &.{},
    src_file_map: src_files.Map = .empty,
    src_files: model.SrcFileChunkList = .{},
    /// The units made, one per compilation unit, or none where units are
    /// not a subset.
    units: []model.Unit = &.{},
    /// Each unit's line tables: its main one, then its inline sites'.
    unit_line_tables: []model.LineTableChunkList = &.{},
    /// Each unit's first inline site line table.
    unit_first_inline_line_tables: []?*model.LineTable = &.{},
    types: table.Table = .{},
    namespaces: ns_map.Map = .{},
    /// Each unit's typedefs; only the first unit's has any.
    unit_typedefs: []model.TypeChunkList = &.{},
    /// Each unit's locals in parts, which wait for the members of types.
    unit_parts: []parts.Locals = &.{},
    /// Each unit's procedures whose names are namespaces'.
    unit_scope_namespaces: []std.ArrayList(ns_map.ScopeNamespace) = &.{},

    pub fn has(c: *const Context, s: Subset) bool {
        return c.p.subset_flags & s.flag() != 0;
    }

    pub fn hasAny(c: *const Context, subsets: []const Subset) bool {
        for (subsets) |s| if (c.has(s)) return true;
        return false;
    }

    pub fn sections(c: *const Context) []const params.Section {
        return c.p.sections;
    }

    /// `p2r_type_ptr_from_itype`: the type made for `itype`, null for none.
    pub fn typeFromItype(c: *const Context, itype: u32) ?*model.Type {
        return c.types.fromItype(itype);
    }
};
