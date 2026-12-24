//! Name maps and the composite lookups: name to procedure or source file,
//! address to unit, scope, procedure, global or line, and back. Ported
//! from the RAD Debugger's `lib_rdi/rdi_parse.c` ("name maps" and
//! "High-Level Composite Lookup Functions") at d33d0a49 (MIT; Epic Games
//! Tools). Records come back by value; where the reference gives a nil
//! record, these give element 0 of its table.

const std = @import("std");
const format = @import("format.zig");
const types = @import("types.zig");
const location = @import("location.zig");
const parse_ = @import("parse.zig");
const lines = @import("lines.zig");

const Parsed = parse_.Parsed;
const View = parse_.View;
const Symbol = format.Symbol;
const Scope = format.Scope;

/// `RDI_ParsedNameMap`.
pub const ParsedNameMap = struct {
    buckets: View(format.NameMapBucket) = .{},
    nodes: View(format.NameMapNode) = .{},
    bucket_count: u64 = 0,
    node_count: u64 = 0,
};

/// `rdi_parsed_from_name_map`.
pub fn parsedFromNameMap(p: *const Parsed, map: format.NameMap) ParsedNameMap {
    const all_buckets = p.table(.name_map_buckets);
    const all_nodes = p.table(.name_map_nodes);
    var out: ParsedNameMap = .{
        .buckets = all_buckets.sub(map.bucket_base_idx, std.math.maxInt(u64)),
        .nodes = all_nodes.sub(map.node_base_idx, std.math.maxInt(u64)),
        .bucket_count = map.bucket_count,
        .node_count = map.node_count,
    };
    if (map.bucket_base_idx > all_buckets.len) {
        out.buckets = .{};
        out.bucket_count = 0;
    }
    if (map.node_base_idx > all_nodes.len) {
        out.nodes = .{};
        out.node_count = 0;
    }
    return out;
}

/// `rdi_name_map_lookup`: the node for `name`, null where there is none.
pub fn nameMapLookup(p: *const Parsed, map: ParsedNameMap, name: []const u8) ?format.NameMapNode {
    if (map.bucket_count == 0) return null;
    const bucket = map.buckets.get(format.hash(name) % map.bucket_count);
    var i: u64 = 0;
    while (i < bucket.node_count) : (i += 1) {
        const node = map.nodes.get(@as(u64, bucket.first_node) + i);
        if (std.mem.eql(u8, p.stringFromIdx(node.string_idx), name)) return node;
    }
    return null;
}

/// A name map node's matches: one held in the node, or a run of indices.
pub const Matches = struct {
    single: u32 = 0,
    run: View(u32) = .{},
    len: u64 = 0,

    pub fn get(m: Matches, i: u64) u32 {
        if (i >= m.len) return 0;
        return if (m.run.len == 0) m.single else m.run.get(i);
    }
};

/// `rdi_matches_from_map_node`.
pub fn matchesFromMapNode(p: *const Parsed, node: ?format.NameMapNode) Matches {
    const n = node orelse return .{};
    if (n.match_count == 1) return .{ .single = n.match_idx_or_idx_run_first, .len = 1 };
    const run = p.idxRunFromFirstCount(n.match_idx_or_idx_run_first, n.match_count);
    return .{ .run = run, .len = run.len };
}

/// The first match of `name` in the name map of `kind`, 0 where none.
fn firstMatch(p: *const Parsed, kind: format.NameMapKind, name: []const u8) u32 {
    const map = parsedFromNameMap(p, p.element(.name_maps, @backingInt(kind)));
    const m = matchesFromMapNode(p, nameMapLookup(p, map, name));
    return if (m.len > 0) m.get(0) else 0;
}

/// `rdi_procedure_from_name`.
pub fn procedureFromName(p: *const Parsed, name: []const u8) Symbol {
    return p.element(.procedures, firstMatch(p, .procedures, name));
}

/// `rdi_name_from_procedure`.
pub fn nameFromProcedure(p: *const Parsed, procedure: Symbol) []const u8 {
    return p.stringFromIdx(procedure.name_string_idx);
}

/// `rdi_root_scope_from_procedure`.
pub fn rootScopeFromProcedure(p: *const Parsed, procedure: Symbol) Scope {
    return p.element(.scopes, procedure.root_scope_idx);
}

fn containerIdx(container_flags: u8, container_idx: u32, kind: u8) u32 {
    return if (container_flags & format.ContainerFlags.kind_mask == kind) container_idx else 0;
}

/// `rdi_container_udt_from_procedure`.
pub fn containerUdtFromProcedure(p: *const Parsed, procedure: Symbol) types.Udt {
    return p.element(.udts, containerIdx(procedure.container_flags, procedure.container_idx, format.ContainerKind.type_kind));
}

/// `rdi_container_scope_from_procedure`.
pub fn containerScopeFromProcedure(p: *const Parsed, procedure: Symbol) Scope {
    return p.element(.scopes, containerIdx(procedure.container_flags, procedure.container_idx, format.ContainerKind.scope));
}

/// `rdi_first_voff_from_procedure`.
pub fn firstVoffFromProcedure(p: *const Parsed, procedure: Symbol) u64 {
    return firstVoffFromScope(p, rootScopeFromProcedure(p, procedure));
}

/// `rdi_opl_voff_from_procedure`.
pub fn oplVoffFromProcedure(p: *const Parsed, procedure: Symbol) u64 {
    return oplVoffFromScope(p, rootScopeFromProcedure(p, procedure));
}

/// `rdi_procedure_from_voff`.
pub fn procedureFromVoff(p: *const Parsed, voff: u64) Symbol {
    return procedureFromScope(p, scopeFromVoff(p, voff));
}

/// `rdi_first_voff_from_scope`.
pub fn firstVoffFromScope(p: *const Parsed, scope: Scope) u64 {
    return p.element(.scope_voff_data, scope.voff_range_first);
}

/// `rdi_opl_voff_from_scope`.
pub fn oplVoffFromScope(p: *const Parsed, scope: Scope) u64 {
    if (scope.voff_range_opl == 0) return 0;
    return p.element(.scope_voff_data, scope.voff_range_opl - 1);
}

/// The index `rdi_scope_from_voff` looks up.
pub fn scopeIdxFromVoff(p: *const Parsed, voff: u64) u64 {
    return @as(u32, @truncate(lines.vmapIdxFromSectionKindVoff(p, .scope_vmap, voff)));
}

/// `rdi_scope_from_voff`: the deepest scope holding `voff`.
pub fn scopeFromVoff(p: *const Parsed, voff: u64) Scope {
    return p.element(.scopes, scopeIdxFromVoff(p, voff));
}

/// `rdi_parent_from_scope`.
pub fn parentFromScope(p: *const Parsed, scope: Scope) Scope {
    return p.element(.scopes, scope.parent_scope_idx);
}

/// `rdi_procedure_from_scope`.
pub fn procedureFromScope(p: *const Parsed, scope: Scope) Symbol {
    return p.element(.procedures, scope.proc_idx);
}

/// `rdi_inline_site_from_scope`.
pub fn inlineSiteFromScope(p: *const Parsed, scope: Scope) format.InlineSite {
    return p.element(.inline_sites, scope.inline_site_idx);
}

/// `rdi_global_variable_from_voff`.
pub fn globalVariableFromVoff(p: *const Parsed, voff: u64) Symbol {
    const idx: u32 = @truncate(lines.vmapIdxFromSectionKindVoff(p, .global_vmap, voff));
    return p.element(.global_variables, idx);
}

/// `rdi_location_from_location_voff`: a location set's case for `voff`,
/// 0 where none is; any other location as it is. A case's range is without
/// its end, where the next one begins; the reference's has it, and so finds
/// a register for one instruction more than it holds the variable.
pub fn locationFromLocationVoff(p: *const Parsed, loc: location.Location, voff: u64) location.Location {
    if (location.kind(loc) != .set) return loc;
    const elems = p.table(.locations_set_elements).sub(location.setFirstIndex(loc), location.setCount(loc));
    for (0..@intCast(elems.len)) |i| {
        const e = elems.get(i);
        if (e.voff_first <= voff and voff < e.voff_opl) return e.location;
    }
    return 0;
}

/// The index `rdi_unit_from_voff` looks up.
pub fn unitIdxFromVoff(p: *const Parsed, voff: u64) u64 {
    return @as(u32, @truncate(lines.vmapIdxFromSectionKindVoff(p, .unit_vmap, voff)));
}

/// `rdi_unit_from_voff`.
pub fn unitFromVoff(p: *const Parsed, voff: u64) format.Unit {
    return p.element(.units, unitIdxFromVoff(p, voff));
}

/// `rdi_line_table_from_unit`.
pub fn lineTableFromUnit(p: *const Parsed, unit: format.Unit) format.LineTable {
    return p.element(.line_tables, unit.line_table_idx);
}

/// `rdi_line_from_voff`: the line at `voff` in its unit's line table.
pub fn lineFromVoff(p: *const Parsed, voff: u64) format.Line {
    return lineFromLineTableVoff(p, lineTableFromUnit(p, unitFromVoff(p, voff)), voff);
}

/// `rdi_line_from_line_table_voff`.
pub fn lineFromLineTableVoff(p: *const Parsed, lt: format.LineTable, voff: u64) format.Line {
    const parsed = lines.parsedFromLineTable(p, lt);
    const idx = lines.lineInfoIdxFromVoff(parsed, voff);
    return if (idx < parsed.count) parsed.lines.get(idx) else .{};
}

/// `rdi_source_file_from_line`.
pub fn sourceFileFromLine(p: *const Parsed, line: format.Line) format.SourceFile {
    return p.element(.source_files, line.file_idx);
}

/// The index `rdi_source_file_from_normal_path` looks up.
pub fn sourceFileIdxFromNormalPath(p: *const Parsed, path: []const u8) u32 {
    return firstMatch(p, .normal_source_paths, path);
}

/// `rdi_source_file_from_normal_path`.
pub fn sourceFileFromNormalPath(p: *const Parsed, path: []const u8) format.SourceFile {
    return p.element(.source_files, sourceFileIdxFromNormalPath(p, path));
}

/// `rdi_normal_path_from_source_file`.
pub fn normalPathFromSourceFile(p: *const Parsed, file: format.SourceFile) []const u8 {
    return p.stringFromIdx(file.normal_full_path_string_idx);
}

/// `rdi_file_path_node_from_source_file`.
pub fn filePathNodeFromSourceFile(p: *const Parsed, file: format.SourceFile) format.FilePathNode {
    return p.element(.file_path_nodes, file.file_path_node_idx);
}

/// `rdi_source_line_map_from_source_file`.
pub fn sourceLineMapFromSourceFile(p: *const Parsed, file: format.SourceFile) format.SourceLineMap {
    return p.element(.source_line_maps, file.source_line_map_idx);
}

/// `rdi_first_voff_from_source_file_line_num`.
pub fn firstVoffFromSourceFileLineNum(p: *const Parsed, file: format.SourceFile, line_num: u32) u64 {
    return firstVoffFromSourceLineMapNum(p, sourceLineMapFromSourceFile(p, file), line_num);
}

/// `rdi_first_voff_from_source_line_map_num`.
pub fn firstVoffFromSourceLineMapNum(p: *const Parsed, map: format.SourceLineMap, line_num: u32) u64 {
    const voffs = lines.lineVoffsFromNum(lines.parsedFromSourceLineMap(p, map), line_num);
    return if (voffs.len != 0) voffs.get(0) else 0;
}

/// `rdi_parent_from_file_path_node`.
pub fn parentFromFilePathNode(p: *const Parsed, node: format.FilePathNode) format.FilePathNode {
    return p.element(.file_path_nodes, node.parent_path_node);
}

/// `rdi_name_from_file_path_node`.
pub fn nameFromFilePathNode(p: *const Parsed, node: format.FilePathNode) []const u8 {
    return p.stringFromIdx(node.name_string_idx);
}
