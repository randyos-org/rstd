//! Building the maker's input: pushing ranges, sections, line sequences,
//! members, location cases and scope ranges, and joining two sets of bake
//! parameters. Ported from the building helpers of the RAD Debugger's
//! `lib_rdi_make/rdi_make.c` at d33d0a49 (MIT; Epic Games Tools). Every
//! function allocates from `arena` and frees nothing.

const std = @import("std");
const chunk_list = @import("chunk_list.zig");
const model = @import("model.zig");

const Allocator = std.mem.Allocator;
const queuePush = chunk_list.queuePush;

/// `rdim_rng1u64_list_push`.
pub fn rng1u64ListPush(arena: Allocator, list: *model.Rng1U64List, r: model.Rng1U64) Allocator.Error!void {
    const n = try arena.create(model.Rng1U64Node);
    n.* = .{ .v = r };
    queuePush(model.Rng1U64Node, &list.first, &list.last, n);
    list.count += 1;
    if (list.count == 1 or r.min < list.min) list.min = r.min;
}

/// `rdim_rng1u64_chunk_list_push`.
pub fn rng1u64ChunkListPush(arena: Allocator, list: *model.Rng1U64ChunkList, chunk_cap: u64, r: model.Rng1U64) Allocator.Error!void {
    (try list.chunks.push(arena, chunk_cap)).* = r;
    if (list.chunks.total_count == 1 or r.min < list.min) list.min = r.min;
}

/// `rdim_binary_section_list_push`.
pub fn binarySectionListPush(arena: Allocator, list: *model.BinarySectionList) Allocator.Error!*model.BinarySection {
    const n = try arena.create(model.BinarySectionNode);
    n.* = .{};
    queuePush(model.BinarySectionNode, &list.first, &list.last, n);
    list.count += 1;
    return &n.v;
}

/// `rdim_src_file_push_line_sequence`: notes that `seq` covers lines of
/// `src_file`, for its source line map.
pub fn srcFilePushLineSequence(arena: Allocator, src_files: *model.SrcFileChunkList, src_file: *model.SrcFile, seq: *model.LineSequence) Allocator.Error!void {
    if (src_file.first_line_map_fragment == null) src_files.extra.source_line_map_count += 1;
    const fragment = try arena.create(model.SrcFileLineMapFragment);
    fragment.* = .{ .seq = seq };
    queuePush(model.SrcFileLineMapFragment, &src_file.first_line_map_fragment, &src_file.last_line_map_fragment, fragment);
    src_file.total_line_count += seq.line_count;
    src_files.extra.total_line_count += seq.line_count;
}

pub const SequenceError = Allocator.Error || error{SequenceSizesDiffer};

/// `rdim_line_table_push_sequence`: `voffs` has one more entry than
/// `line_nums`, and `col_nums`, if any, twice as many. The slices are kept,
/// not copied.
pub fn lineTablePushSequence(
    arena: Allocator,
    line_tables: *model.LineTableChunkList,
    line_table: *model.LineTable,
    src_file: ?*model.SrcFile,
    voffs: []const u64,
    line_nums: []const u32,
    col_nums: ?[]const u16,
) SequenceError!*model.LineSequence {
    const line_count: u64 = line_nums.len;
    if (voffs.len != line_nums.len + 1) return error.SequenceSizesDiffer;
    if (col_nums) |c| if (c.len != 2 * line_nums.len) return error.SequenceSizesDiffer;
    const n = try arena.create(model.LineSequenceNode);
    n.* = .{ .v = .{ .src_file = src_file, .voffs = voffs, .line_nums = line_nums, .col_nums = col_nums, .line_count = line_count } };
    queuePush(model.LineSequenceNode, &line_table.first_seq, &line_table.last_seq, n);
    const col_count: u64 = if (col_nums != null) line_count * 2 else 0;
    line_table.seq_count += 1;
    line_table.line_count += line_count;
    line_table.col_count += col_count;
    line_tables.extra.total_seq_count += 1;
    line_tables.extra.total_line_count += line_count;
    line_tables.extra.total_col_count += col_count;
    return &n.v;
}

/// `rdim_udt_push_member`.
pub fn udtPushMember(arena: Allocator, list: *model.UdtChunkList, udt: *model.Udt) Allocator.Error!*model.UdtMember {
    const mem = try arena.create(model.UdtMember);
    mem.* = .{};
    queuePush(model.UdtMember, &udt.first_member, &udt.last_member, mem);
    udt.member_count += 1;
    list.extra.total_member_count += 1;
    return mem;
}

/// `rdim_udt_push_enum_val`.
pub fn udtPushEnumVal(arena: Allocator, list: *model.UdtChunkList, udt: *model.Udt) Allocator.Error!*model.UdtEnumVal {
    const val = try arena.create(model.UdtEnumVal);
    val.* = .{};
    queuePush(model.UdtEnumVal, &udt.first_enum_val, &udt.last_enum_val, val);
    udt.enum_val_count += 1;
    list.extra.total_enum_val_count += 1;
    return val;
}

/// `rdim_location_case_list_push`.
pub fn locationCaseListPush(arena: Allocator, cases: *model.LocationCaseList, loc: model.Location, range: model.Rng1U64) Allocator.Error!void {
    const n = try arena.create(model.LocationCase);
    n.* = .{ .location = loc, .voff_range = range };
    queuePush(model.LocationCase, &cases.first, &cases.last, n);
    cases.count += 1;
}

/// `rdim_scope_push_voff_range`.
pub fn scopePushVoffRange(arena: Allocator, list: *model.ScopeChunkList, scope: *model.Scope, range: model.Rng1U64) Allocator.Error!void {
    try rng1u64ListPush(arena, &scope.voff_ranges, range);
    list.extra.scope_voff_count += 2;
}

/// `rdim_bake_params_concat_in_place`: joins `src` into `dst`. Top-level
/// fields `dst` lacks come from `src`; binary sections whose names `dst`
/// already has are dropped; the chunk lists move over, emptying `src`'s.
pub fn bakeParamsConcatInPlace(dst: *model.BakeParams, src: *model.BakeParams) void {
    dst.subset_flags |= src.subset_flags;
    const d = &dst.top_level_info;
    const s = src.top_level_info;
    if (d.arch == .null) d.arch = s.arch;
    if (d.exe_name.len == 0) d.exe_name = s.exe_name;
    if (d.exe_hash == 0) d.exe_hash = s.exe_hash;
    if (d.voff_max == 0) d.voff_max = s.voff_max;
    if (std.mem.allEqual(u8, &d.guid.bytes, 0)) d.guid = s.guid;
    if (d.producer_name.len == 0) d.producer_name = s.producer_name;

    // The reference hashes the names `dst` had before; a linear search of
    // those finds the same duplicates.
    const old_last = dst.binary_sections.last;
    var it = src.binary_sections.first;
    while (it) |n| {
        it = n.next;
        if (!hasSectionNamed(dst.binary_sections.first, old_last, n.v.name)) {
            queuePush(model.BinarySectionNode, &dst.binary_sections.first, &dst.binary_sections.last, n);
            dst.binary_sections.count += 1;
        }
    }

    dst.units.concatInPlace(&src.units);
    dst.types.concatInPlace(&src.types);
    dst.udts.concatInPlace(&src.udts);
    dst.src_files.concatInPlace(&src.src_files);
    dst.line_tables.concatInPlace(&src.line_tables);
    dst.namespaces.concatInPlace(&src.namespaces);
}

fn hasSectionNamed(first: ?*model.BinarySectionNode, last: ?*model.BinarySectionNode, name: []const u8) bool {
    const end = last orelse return false;
    var it = first;
    while (it) |n| : (it = n.next) {
        if (std.mem.eql(u8, n.v.name, name)) return true;
        if (n == end) break;
    }
    return false;
}
