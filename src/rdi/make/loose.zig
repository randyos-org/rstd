//! The maker's input from other sources: top-level info for an image, and
//! an RDI file read back into bake parameters. Ported from the RAD
//! Debugger's `rdi_make/rdi_make_local.c` (`rdim_make_top_level_info`,
//! `rdim_loose_from_rdi`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("../format.zig");
const parse_ = @import("../parse.zig");
const lines = @import("../lines.zig");
const local = @import("../local.zig");
const model = @import("model.zig");
const building = @import("building.zig");

const Allocator = std.mem.Allocator;
const Parsed = parse_.Parsed;

/// `rdim_make_top_level_info`: the architecture, hash and highest address
/// of an image with `sections`. As in the reference, the image's name is
/// not stored; the producer's name, the reference's build title, is
/// given.
pub fn makeTopLevelInfo(image_name: []const u8, arch: std.Target.Cpu.Arch, exe_hash: u64, sections: model.BinarySectionList, producer_name: []const u8) model.TopLevelInfo {
    _ = image_name;
    var voff_max: u64 = 0;
    var it = sections.first;
    while (it) |n| : (it = n.next) voff_max = @max(voff_max, n.v.voff_opl);
    return .{ .arch = local.archFromCpuArch(arch), .exe_hash = exe_hash, .voff_max = voff_max, .producer_name = producer_name };
}

fn checksumBytes(arena: Allocator, p: *const Parsed, f: format.SourceFile) Allocator.Error![]const u8 {
    switch (f.checksum_kind) {
        .md5 => {
            const v = p.element(.md5_checksums, f.checksum_idx);
            return arena.dupe(u8, &v.bytes);
        },
        .sha1 => {
            const v = p.element(.sha1_checksums, f.checksum_idx);
            return arena.dupe(u8, &v.bytes);
        },
        .sha256 => {
            const v = p.element(.sha256_checksums, f.checksum_idx);
            return arena.dupe(u8, &v.bytes);
        },
        .timestamp => {
            const v = p.element(.timestamps, f.checksum_idx);
            return arena.dupe(u8, std.mem.asBytes(&v));
        },
        else => return "",
    }
}

/// `rdim_loose_from_rdi`: the top-level info, binary sections, source
/// files and units (with their address ranges and line tables) of `p`,
/// as bake parameters. Strings point into `p`'s data; the rest is
/// allocated from `arena`. As in the reference, the nil unit and source
/// file come along as the first of each, and types, symbols and scopes
/// are not read back.
pub fn looseFromRdi(arena: Allocator, subset_flags: model.SubsetFlags, p: *const Parsed) Allocator.Error!model.BakeParams {
    var bp: model.BakeParams = .{ .subset_flags = subset_flags };

    const tli = p.element(.top_level_info, 0);
    bp.top_level_info = .{
        .arch = tli.arch,
        .exe_name = p.stringFromIdx(tli.exe_name_string_idx),
        .exe_hash = tli.exe_hash,
        .voff_max = tli.voff_max,
        .guid = tli.guid,
        .producer_name = p.stringFromIdx(tli.producer_name_string_idx),
    };

    const bsecs = p.table(.binary_sections);
    for (0..@intCast(bsecs.len)) |i| {
        const v = bsecs.get(i);
        const dst = try building.binarySectionListPush(arena, &bp.binary_sections);
        dst.* = .{ .name = p.stringFromIdx(v.name_string_idx), .flags = v.flags, .voff_first = v.voff_first, .voff_opl = v.voff_opl, .foff_first = v.foff_first, .foff_opl = v.foff_opl };
    }

    // Each unit's address ranges, from the unit address map.
    const units = p.table(.units);
    const unit_ranges = try arena.alloc(model.Rng1U64ChunkList, @intCast(units.len));
    @memset(unit_ranges, .{});
    const unit_vmap = p.table(.unit_vmap);
    if (unit_vmap.len > 0) {
        for (0..@intCast(unit_vmap.len - 1)) |i| {
            const e = unit_vmap.get(i);
            if (e.idx >= unit_ranges.len) continue;
            try building.rng1u64ChunkListPush(arena, &unit_ranges[@intCast(e.idx)], 256, .{ .min = e.voff, .max = unit_vmap.get(i + 1).voff });
        }
    }

    const files = p.table(.source_files);
    const file_from_idx = try arena.alloc(*model.SrcFile, @intCast(files.len));
    for (file_from_idx, 0..) |*slot, i| {
        const src = files.get(i);
        const dst = try bp.src_files.push(arena, files.len);
        dst.path = try local.pathFromPathNodeIdx(arena, p, src.file_path_node_idx);
        dst.checksum_kind = src.checksum_kind;
        dst.checksum = try checksumBytes(arena, p, src);
        slot.* = dst;
    }

    for (0..@intCast(units.len)) |unit_idx| {
        const src = units.get(unit_idx);
        const dst = try bp.units.push(arena, 64);
        dst.unit_name = p.stringFromIdx(src.unit_name_string_idx);
        dst.compiler_name = p.stringFromIdx(src.compiler_name_string_idx);
        dst.source_file = try local.pathFromPathNodeIdx(arena, p, src.source_file_path_node);
        dst.object_file = try local.pathFromPathNodeIdx(arena, p, src.object_file_path_node);
        dst.archive_file = try local.pathFromPathNodeIdx(arena, p, src.archive_file_path_node);
        dst.build_path = try local.pathFromPathNodeIdx(arena, p, src.build_path_node);
        dst.language = src.language;
        dst.voff_ranges = unit_ranges[unit_idx];
        const lt = try bp.line_tables.push(arena, 64);
        dst.line_table = lt;
        try lineTableFromRdi(arena, p, &bp.line_tables, lt, src.line_table_idx, file_from_idx);
    }
    return bp;
}

/// A unit's line table, split into a sequence wherever the source file
/// changes. The reference writes each sequence's line numbers at their
/// index in the table, past the end of the sequence's own array; here
/// they start at the sequence's first.
fn lineTableFromRdi(arena: Allocator, p: *const Parsed, line_tables: *model.LineTableChunkList, dst: *model.LineTable, line_table_idx: u32, file_from_idx: []const *model.SrcFile) Allocator.Error!void {
    const lt = lines.parsedFromLineTable(p, p.element(.line_tables, line_table_idx));
    var seq_file: ?*model.SrcFile = null;
    var seq_start: u64 = 0;
    var line_idx: u64 = 0;
    while (line_idx <= lt.count) : (line_idx += 1) {
        var next_file: ?*model.SrcFile = null;
        if (line_idx < lt.count) {
            const file_idx = lt.lines.get(line_idx).file_idx;
            if (file_idx < file_from_idx.len) next_file = file_from_idx[file_idx];
        }
        if (next_file != seq_file) {
            if (seq_file) |f| {
                const n: usize = @intCast(line_idx - seq_start);
                const line_nums = try arena.alloc(u32, n);
                for (line_nums, 0..) |*d, i| d.* = lt.lines.get(seq_start + i).line_num;
                const voffs = try arena.alloc(u64, n + 1);
                for (voffs, 0..) |*d, i| d.* = lt.voffs.get(seq_start + i);
                _ = building.lineTablePushSequence(arena, line_tables, dst, f, voffs, line_nums, null) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // one more address than lines, no columns: always agree
                    error.SequenceSizesDiffer => unreachable,
                };
            }
            seq_file = next_file;
            seq_start = line_idx;
        }
    }
}
