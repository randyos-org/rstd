//! The CodeView to RDI conversion: its stages in the reference's order,
//! the per-unit ones run on several threads, and the bake parameters they
//! make. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const format = @import("../../format.zig");
const model = @import("../../make/model.zig");
const building = @import("../../make/building.zig");
const params = @import("params.zig");
const helpers = @import("helpers.zig");
const canonical = @import("canonical.zig");
const context = @import("context.zig");
const parallel = @import("parallel.zig");
const link_names = @import("link_names.zig");
const c13_info = @import("c13_info.zig");
const src_files = @import("src_files.zig");
const units = @import("units.zig");
const inline_lines = @import("inline_lines.zig");
const walker = @import("symbols/walker.zig");
const parts = @import("symbols/parts.zig");
const pubs = @import("symbols/pubs.zig");
const fwd_map = @import("types/fwd_map.zig");
const chains = @import("types/chains.zig");
const type_build = @import("types/build.zig");
const ns_from_types = @import("namespaces/from_types.zig");
const ns_from_symbols = @import("namespaces/from_symbols.zig");
const ns_build = @import("namespaces/build.zig");
const ns_map = @import("namespaces/map.zig");
const udt_build = @import("udts/build.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

pub const Error = Allocator.Error || error{
    /// A TPI or IPI's type indices do not match its records, or overlap
    /// the built-in types.
    BadTypeIndices,
};

/// The leaf stream checks at the start of `cv2r_convert`.
fn checkLeafStream(leaf: params.LeafStream) Error!void {
    if (leaf.itype_opl < leaf.itype_first) return error.BadTypeIndices;
    if (leaf.stream.count() != @as(u64, leaf.itype_opl) - leaf.itype_first) return error.BadTypeIndices;
    if (leaf.itype_first < codeview.kinds.min_complex_type_index and leaf.itype_opl != 0) return error.BadTypeIndices;
    if (leaf.stream.count() == 0 and leaf.stream.data.len != 0) return error.BadTypeIndices;
    if (leaf.stream.count() != 0) {
        _ = codeview.LeafStream.make(leaf.stream.data, leaf.stream.align_to, leaf.stream.offsets) catch return error.BadTypeIndices;
    }
}

/// `cv2r_convert`: the bake parameters of `p`'s units, allocated from
/// `arena`, which must be safe to use from several threads when
/// `p.thread_count` is more than one. The reference logs and returns
/// nothing for type streams whose indices do not match; here that is an
/// error.
pub fn convert(arena: Allocator, p: *const params.ConvertParams) Error!model.BakeParams {
    try checkLeafStream(p.tpi_leaf);
    try checkLeafStream(p.ipi_leaf);
    var unpacked = p.*;
    if (unpacked.tpi_leaf.itype_opl == 0) {
        unpacked.tpi_leaf = .{ .itype_first = codeview.kinds.min_complex_type_index, .itype_opl = codeview.kinds.min_complex_type_index };
    }

    var c: Context = .{
        .arena = arena,
        .p = &unpacked,
        .make_procedures = hasAny(p, &.{ .procedures, .procedure_name_map, .link_name_procedure_name_map }),
        .make_global_vars = hasAny(p, &.{ .global_variables, .global_variable_name_map }),
        .make_thread_vars = hasAny(p, &.{ .thread_variables, .thread_variable_name_map }),
    };
    for (p.comp_units) |u| {
        c.arch = canonical.archFromCvArch(u.sym.info.arch);
        if (c.arch != .null) break;
    }
    if (p.comp_units.len != 0) c.link_names = try link_names.build(arena, p.comp_units[0].sym, p.sections, c.make_procedures);

    // C13 line info and the files each unit names
    c.c13_infos = try arena.alloc(c13_info.C13Info, p.comp_units.len);
    const unit_stubs = try arena.alloc([]const src_files.Stub, p.comp_units.len);
    try parallel.run(p.thread_count, p.comp_units.len, &c, c13Stage);
    try parallel.run(p.thread_count, p.comp_units.len, GatherStage{ .c = &c, .out = unit_stubs }, GatherStage.each);

    // one source file per path, consumed by every subset
    if (c.hasAny(&.{ .normal_source_path_name_map, .line_info, .source_line_maps, .inline_line_info })) {
        c.src_file_map = try src_files.buildMap(arena, &c.src_files, unit_stubs);
    }

    // units and their line tables
    var all_units: model.UnitChunkList = .{};
    if (c.has(.units)) {
        for (p.comp_units) |_| _ = try all_units.push(arena, p.comp_units.len);
        if (all_units.first) |n| c.units = n.items();
    }
    c.unit_line_tables = try arena.alloc(model.LineTableChunkList, p.comp_units.len);
    @memset(c.unit_line_tables, .{});
    c.unit_first_inline_line_tables = try arena.alloc(?*model.LineTable, p.comp_units.len);
    @memset(c.unit_first_inline_line_tables, null);
    if (c.hasAny(&.{ .units, .normal_source_path_name_map, .line_info, .source_line_maps, .inline_line_info })) {
        try parallel.run(p.thread_count, p.comp_units.len, &c, unitStage);
    }

    // every line table, in unit order, and each sequence to its file
    var all_line_tables: model.LineTableChunkList = .{};
    for (c.unit_line_tables) |*lt| all_line_tables.concatInPlace(lt);
    var ltn = all_line_tables.first;
    while (ltn) |n| : (ltn = n.next) {
        for (n.items()) |*lt| {
            var seq = lt.first_seq;
            while (seq) |s| : (seq = s.next) {
                if (s.v.src_file) |f| try building.srcFilePushLineSequence(arena, &c.src_files, f, &s.v);
            }
        }
    }

    // types, and the namespaces their names imply
    const tpi = &c.p.tpi_leaf;
    c.types = try .init(arena, tpi.itype_first, tpi.itype_opl);
    if (c.has(.types)) {
        try fwd_map.fill(&c);
        try chains.fill(&c);
    }
    c.namespaces = try ns_from_types.gather(&c);
    var all_types: model.TypeChunkList = if (c.has(.types)) try type_build.build(&c) else .{};

    // the namespaces the symbols imply, then the symbols
    const makes_symbols = c.hasAny(&symbol_subsets);
    if (makes_symbols) {
        try ns_from_symbols.markScopes(&c);
        try ns_from_symbols.gatherOnlyInSymbols(&c);
    }
    var all_namespaces = try ns_build.build(&c);
    c.unit_typedefs = try arena.alloc(model.TypeChunkList, p.comp_units.len);
    @memset(c.unit_typedefs, .{});
    c.unit_scope_namespaces = try arena.alloc(std.ArrayList(ns_map.ScopeNamespace), p.comp_units.len);
    @memset(c.unit_scope_namespaces, .empty);
    c.unit_parts = try arena.alloc(parts.Locals, p.comp_units.len);
    @memset(c.unit_parts, .empty);
    if (makes_symbols) try parallel.run(p.thread_count, p.comp_units.len, &c, symbolStage);
    if (p.comp_units.len != 0 and c.units.len != 0) try pubs.produceStubs(&c, arena, &c.units[0]);

    // what the symbols tell of the namespaces, the typedefs, the UDTs
    ns_build.upgradeWithScopes(&c);
    ns_build.upgradeWithContainers(&c, &all_namespaces);
    for (c.unit_typedefs) |*list| all_types.concatInPlace(list);
    const all_udts = try udt_build.build(&c);
    if (makes_symbols) try parallel.run(p.thread_count, p.comp_units.len, &c, partsStage);

    return bundle(&c, .{ .units = all_units, .line_tables = all_line_tables, .namespaces = all_namespaces, .types = all_types, .udts = all_udts });
}

/// The subsets that need the symbols converted.
const symbol_subsets = [_]model.Subset{
    .procedures,               .global_variables,         .thread_variables,   .scopes,            .locals,
    .global_variable_name_map, .thread_variable_name_map, .procedure_name_map, .constant_name_map, .link_name_procedure_name_map,
    .types,
};

fn hasAny(p: *const params.ConvertParams, subsets: []const model.Subset) bool {
    for (subsets) |s| if (p.subset_flags & s.flag() != 0) return true;
    return false;
}

fn c13Stage(c: *Context, i: usize) Allocator.Error!void {
    c.c13_infos[i] = try c13_info.fromUnit(c.arena, &c.p.comp_units[i], c.p.sections);
}

const GatherStage = struct {
    c: *const Context,
    out: [][]const src_files.Stub,

    fn each(s: GatherStage, i: usize) Allocator.Error!void {
        s.out[i] = try src_files.gatherUnit(s.c.arena, &s.c.p.comp_units[i], &s.c.c13_infos[i], s.c.p.sections);
    }
};

fn unitStage(c: *Context, i: usize) Allocator.Error!void {
    const unit = &c.p.comp_units[i];
    const info = &c.c13_infos[i];
    const line_tables = &c.unit_line_tables[i];
    var line_table: ?*model.LineTable = null;
    if (c.hasAny(&.{ .line_info, .source_line_maps })) line_table = try units.mainLineTable(c.arena, line_tables, info, &c.src_file_map);
    if (c.units.len != 0) units.fillUnit(&c.units[i], unit, line_table);
    if (c.has(.inline_line_info) and c.has(.scopes)) {
        c.unit_first_inline_line_tables[i] = try inline_lines.build(c.arena, line_tables, unit, info, c.p.sections, &c.src_file_map);
    }
}

fn symbolStage(c: *Context, i: usize) Allocator.Error!void {
    if (c.units.len != 0) return walker.convertUnit(c, c.arena, i, &c.units[i]);
    // without units the symbols are made and dropped, as in the reference
    var empty: model.Unit = .{};
    try walker.convertUnit(c, c.arena, i, &empty);
}

fn partsStage(c: *Context, i: usize) Allocator.Error!void {
    try parts.finish(c.arena, c.arch, c.unit_parts[i].items);
}

/// The lists the stages made.
const Made = struct {
    units: model.UnitChunkList,
    line_tables: model.LineTableChunkList,
    namespaces: model.NamespaceChunkList,
    types: model.TypeChunkList,
    udts: model.UdtChunkList,
};

/// "bundle all outputs".
fn bundle(c: *const Context, made: Made) Allocator.Error!model.BakeParams {
    const p = c.p;
    var voff_max: u64 = 0;
    for (p.sections) |s| voff_max = @max(voff_max, s.voff + s.vsize);
    var info: model.TopLevelInfo = .{
        .arch = c.arch,
        .exe_name = helpers.skipLastSlash(p.exe_name),
        .exe_hash = format.hash(p.exe_data),
        .voff_max = voff_max,
    };
    if (!p.deterministic) {
        info.guid = p.guid;
        info.producer_name = p.producer_name;
    }
    var binary_sections: model.BinarySectionList = .{};
    if (c.has(.binary_sections)) {
        for (p.sections) |s| {
            const sec = try building.binarySectionListPush(c.arena, &binary_sections);
            sec.* = .{
                .name = s.name,
                .flags = s.flags,
                .voff_first = s.voff,
                .voff_opl = s.voff + s.vsize,
                .foff_first = s.foff,
                .foff_opl = s.foff + s.fsize,
            };
        }
    }
    return .{
        .subset_flags = p.subset_flags,
        .top_level_info = info,
        .binary_sections = binary_sections,
        .units = made.units,
        .namespaces = made.namespaces,
        .types = made.types,
        .udts = made.udts,
        .src_files = c.src_files,
        .line_tables = made.line_tables,
    };
}
