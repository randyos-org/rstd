//! The file stages of a bake: the interned path tree, source files with
//! their checksums and source line maps (line to addresses), and the file
//! path nodes. Ported from `rdim_bake` ("build interned path tree", the
//! "src line map" stages, "bake src files", "bake checksums", "bake file
//! paths") of the RAD Debugger's `rdi_make/rdi_make_local.c` at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("../format.zig");
const model = @import("model.zig");
const chunk_list = @import("chunk_list.zig");
const strings = @import("strings.zig");
const paths = @import("paths.zig");
const bake_state = @import("bake_state.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;
const ChecksumKind = format.ChecksumKind;

/// "build interned path tree": "<nil>", each unit's paths, then each
/// source file's, which its node points back to.
pub fn buildPathTree(s: *State) Allocator.Error!void {
    const tree = &s.path_tree;
    _ = try paths.treeInsert(s.scratch, tree, "<nil>");
    var unit_it = s.params.units.first;
    while (unit_it) |n| : (unit_it = n.next) {
        for (n.items()) |*u| {
            for ([_][]const u8{ u.source_file, u.object_file, u.archive_file, u.build_path }) |p| {
                _ = try paths.treeInsert(s.scratch, tree, p);
            }
        }
    }
    var file_it = s.params.src_files.first;
    while (file_it) |n| : (file_it = n.next) {
        for (n.items()) |*f| {
            const node = try paths.treeInsert(s.scratch, tree, f.path);
            node.src_file = f;
        }
    }
}

/// A line's address range in a source line map, in the order met.
const LineRange = struct {
    line_num: u32,
    voff_first: u64,

    fn lessThan(_: void, a: LineRange, b: LineRange) bool {
        return a.line_num < b.line_num;
    }
};

/// The ranges of a source file's sequences, by line, stably: what the
/// reference's line-bucketed map and sorted keys give.
fn lineRanges(arena: Allocator, f: *const model.SrcFile) Allocator.Error![]LineRange {
    var ranges: std.ArrayList(LineRange) = .empty;
    var frag = f.first_line_map_fragment;
    while (frag) |fr| : (frag = fr.next) {
        const seq = fr.seq;
        for (0..@intCast(seq.line_count)) |i| {
            try ranges.append(arena, .{ .line_num = seq.line_nums[i], .voff_first = seq.voffs[i] });
        }
    }
    std.mem.sort(LineRange, ranges.items, {}, LineRange.lessThan);
    return ranges.items;
}

fn hasChecksum(f: *const model.SrcFile) bool {
    const k = @backingInt(f.checksum_kind);
    return k > @backingInt(ChecksumKind.null) and k < ChecksumKind.count and f.checksum.len != 0;
}

/// "bake src files" and "bake checksums", with the source line maps of
/// "gather" and "sort line-bucketed src line map data".
pub fn bakeSrcFiles(s: *State) Allocator.Error!void {
    const p = s.params;
    const files_count = p.src_files.total_count;

    // Counts first, as the reference's layout pass.
    var map_count: u64 = 0;
    var fragment_files: u64 = 0;
    var num_total: u64 = 0;
    var voff_total: u64 = 0;
    var checksum_counts: [ChecksumKind.count]u64 = @splat(0);
    const file_ranges = try s.scratch.alloc([]LineRange, @intCast(files_count));
    var i: usize = 0;
    var it = p.src_files.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*f| {
            if (i >= file_ranges.len) break;
            if (f.first_line_map_fragment != null) fragment_files += 1;
            file_ranges[i] = if (s.make_source_line_maps) try lineRanges(s.scratch, f) else &.{};
            const ranges = file_ranges[i];
            if (ranges.len != 0) map_count += 1;
            num_total += distinctLines(ranges);
            voff_total += ranges.len;
            if (hasChecksum(f)) checksum_counts[@backingInt(f.checksum_kind)] += 1;
            i += 1;
        }
    }

    const files = try bake_state.allocZeroed(s.arena, format.SourceFile, files_count + 1);
    var maps: []format.SourceLineMap = &.{};
    var nums: []u32 = &.{};
    var rngs: []u32 = &.{};
    var voffs: []u64 = &.{};
    if (s.make_source_line_maps) {
        const maps_count = fragment_files + 1;
        maps = try bake_state.allocZeroed(s.arena, format.SourceLineMap, maps_count);
        nums = try bake_state.allocZeroed(s.arena, u32, num_total);
        rngs = try bake_state.allocZeroed(s.arena, u32, num_total + maps_count);
        voffs = try bake_state.allocZeroed(s.arena, u64, voff_total);
    }
    const md5s = try bake_state.allocZeroed(s.arena, format.Md5, checksum_counts[1] + 1);
    const sha1s = try bake_state.allocZeroed(s.arena, format.Sha1, checksum_counts[2] + 1);
    const sha256s = try bake_state.allocZeroed(s.arena, format.Sha256, checksum_counts[3] + 1);
    const timestamps = try bake_state.allocZeroed(s.arena, u64, checksum_counts[4] + 1);

    var num_off: u64 = 0;
    var map_off: u64 = 1;
    var voff_off: u64 = 0;
    var checksum_offs: [ChecksumKind.count]u64 = @splat(1);
    i = 0;
    it = p.src_files.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*f| {
            if (i >= file_ranges.len) break;
            const dst = &files[i + 1];
            const ranges = file_ranges[i];
            i += 1;
            dst.file_path_node_idx = s.pathIdx(f.path);
            dst.normal_full_path_string_idx = s.stringIdx(try strings.normalizedFromPath(s.scratch, f.path));
            dst.source_line_map_idx = if (ranges.len != 0) @truncate(map_off) else 0;
            dst.checksum_kind = f.checksum_kind;
            if (hasChecksum(f)) {
                const k = @backingInt(f.checksum_kind);
                dst.checksum_idx = @truncate(checksum_offs[k]);
                const at: usize = @intCast(checksum_offs[k]);
                switch (f.checksum_kind) {
                    .md5 => copyChecksum(&md5s[at].bytes, f.checksum),
                    .sha1 => copyChecksum(&sha1s[at].bytes, f.checksum),
                    .sha256 => copyChecksum(&sha256s[at].bytes, f.checksum),
                    .timestamp => copyChecksum(std.mem.asBytes(&timestamps[at]), f.checksum),
                    else => {},
                }
                checksum_offs[k] += 1;
            }
            if (ranges.len == 0) continue;

            const line_count = distinctLines(ranges);
            const rng_off = num_off + map_off;
            const map = &maps[@intCast(map_off)];
            map.line_count = @truncate(line_count);
            map.voff_count = @truncate(ranges.len);
            map.line_map_nums_base_idx = @truncate(num_off);
            map.line_map_range_base_idx = @truncate(rng_off);
            map.line_map_voff_base_idx = @truncate(voff_off);
            const dst_nums = nums[@intCast(num_off)..][0..@intCast(line_count)];
            const dst_rngs = rngs[@intCast(rng_off)..][0..@intCast(line_count + 1)];
            const dst_voffs = voffs[@intCast(voff_off)..][0..ranges.len];
            var line_idx: usize = 0;
            for (ranges, dst_voffs, 0..) |r, *v, j| {
                if (j == 0 or r.line_num != ranges[j - 1].line_num) {
                    dst_nums[line_idx] = r.line_num;
                    dst_rngs[line_idx] = @truncate(j);
                    line_idx += 1;
                }
                v.* = r.voff_first;
            }
            dst_rngs[@intCast(line_count)] = @truncate(ranges.len);
            map_off += 1;
            num_off += line_count;
            voff_off += ranges.len;
        }
    }

    s.put(.source_files, files);
    s.put(.source_line_maps, maps);
    s.put(.source_line_map_numbers, nums);
    s.put(.source_line_map_ranges, rngs);
    s.put(.source_line_map_voffs, voffs);
    s.put(.md5_checksums, md5s);
    s.put(.sha1_checksums, sha1s);
    s.put(.sha256_checksums, sha256s);
    s.put(.timestamps, timestamps);
}

fn distinctLines(ranges: []const LineRange) u64 {
    var n: u64 = 0;
    for (ranges, 0..) |r, j| {
        if (j == 0 or r.line_num != ranges[j - 1].line_num) n += 1;
    }
    return n;
}

fn copyChecksum(dst: []u8, src: []const u8) void {
    const n = @min(dst.len, src.len);
    @memcpy(dst[0..n], src[0..n]);
}

/// "bake file paths": the path tree's nodes in the order made.
pub fn bakeFilePaths(s: *State) Allocator.Error!void {
    const nodes = try bake_state.allocZeroed(s.arena, format.FilePathNode, s.path_tree.count);
    var it = s.path_tree.first;
    var i: usize = 0;
    while (it) |src| : (it = src.next_order) {
        if (i >= nodes.len) break;
        const dst = &nodes[i];
        i += 1;
        dst.name_string_idx = s.stringIdx(src.name);
        dst.source_file_idx = @truncate(chunk_list.idxOf(src.src_file));
        if (src.parent) |parent| dst.parent_path_node = parent.idx;
        if (src.first_child) |child| dst.first_child = child.idx;
        if (src.next_sibling) |sib| dst.next_sibling = sib.idx;
    }
    s.put(.file_path_nodes, nodes);
}
