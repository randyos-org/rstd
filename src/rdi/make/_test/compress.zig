//! Tests of packing a bake's sections and of reading a file back into
//! bake parameters.

const std = @import("std");
const format = @import("../../format.zig");
const parse_ = @import("../../parse.zig");
const model = @import("../model.zig");
const sections = @import("../sections.zig");
const baking = @import("../bake.zig");
const compression = @import("../compress.zig");
const loose = @import("../loose.zig");
const building = @import("../building.zig");
const sample = @import("sample.zig");

const testing = std.testing;
const gpa = testing.allocator;

test "rdi make: packed sections unpack to the sections baked" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var params = try sample.buildBig(arena, 40);
    const baked = (try baking.bake(arena, &params, 4)).section_bundle;

    const packed_one = try compression.compress(arena, &baked, .lzb, 1);
    const packed_many = try compression.compress(arena, &baked, .lzb, 4);
    const bytes_one = try sections.fileBytes(gpa, &packed_one);
    defer gpa.free(bytes_one);
    const bytes_many = try sections.fileBytes(gpa, &packed_many);
    defer gpa.free(bytes_many);
    try testing.expectEqualSlices(u8, bytes_one, bytes_many);

    var packed_count: usize = 0;
    for (packed_one.sections, baked.sections) |s, b| {
        try testing.expectEqual(b.unpacked_size, s.unpacked_size);
        if (s.encoding == .lzb) {
            packed_count += 1;
            try testing.expect(s.data.len < b.data.len);
        } else {
            try testing.expectEqual(b.data.ptr, s.data.ptr);
        }
    }
    // the address maps, strings and line info at least
    try testing.expect(packed_count >= 4);
    try testing.expectEqual(format.SectionEncoding.lzb, packed_one.sections[@backingInt(format.SectionKind.scope_vmap)].encoding);

    const packed_file = try parse_.parse(bytes_one);
    try testing.expect(packed_file.hasCompressedSections());
    const unpacked = try packed_file.decompressAlloc(gpa);
    defer gpa.free(unpacked);
    const p = try parse_.parse(unpacked);
    try testing.expect(!p.hasCompressedSections());
    for (baked.sections, 0..) |b, k| {
        // an empty section reads as the nil element
        if (b.data.len == 0) continue;
        const raw = p.sectionRawData(@fromBackingInt(@as(u32, @intCast(k))));
        try testing.expectEqualSlices(u8, b.data, raw.data);
    }
    try testing.expectEqualStrings("proc29", p.nameFromProcedure(p.procedureFromVoff(0x17420)));

    // No Zstandard encoder: every section stays as it was.
    const zstd = try compression.compress(arena, &baked, .zstd, 2);
    for (zstd.sections, baked.sections) |z, b| {
        try testing.expectEqual(format.SectionEncoding.unpacked, z.encoding);
        try testing.expectEqual(b.data.ptr, z.data.ptr);
    }
}

test "rdi make: a file read back bakes to the same units, lines and files" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s = try sample.build(arena);
    const first = try sections.fileBytes(gpa, &(try baking.bake(arena, &s.params, 1)).section_bundle);
    defer gpa.free(first);
    const p = try parse_.parse(first);

    var params = try loose.looseFromRdi(arena, model.subset_flag_all, &p);
    try testing.expectEqualStrings("sample.exe", params.top_level_info.exe_name);
    try testing.expectEqual(@as(u64, 3), params.binary_sections.count);
    // the nil unit and source file come along
    try testing.expectEqual(@as(u64, 3), params.units.total_count);
    try testing.expectEqual(@as(u64, 3), params.src_files.total_count);

    const again = try sections.fileBytes(gpa, &(try baking.bake(arena, &params, 2)).section_bundle);
    defer gpa.free(again);
    const q = try parse_.parse(again);
    try testing.expectEqualStrings("main.c", q.stringFromIdx(q.unitFromVoff(0x1500).unit_name_string_idx));
    try testing.expectEqualStrings("util.c", q.stringFromIdx(q.unitFromVoff(0x2500).unit_name_string_idx));
    try testing.expectEqual(@as(u32, 11), q.lineFromVoff(0x1015).line_num);
    try testing.expectEqual(@as(u32, 5), q.lineFromVoff(0x1045).line_num);
    try testing.expectEqual(@as(u32, 11), q.lineFromVoff(0x1065).line_num);
    try testing.expectEqualStrings("c:/src/util.h", q.normalPathFromSourceFile(q.sourceFileFromLine(q.lineFromVoff(0x1045))));
    const main_c = q.sourceFileFromNormalPath("c:/src/main.c");
    try testing.expectEqual(format.ChecksumKind.md5, main_c.checksum_kind);
    try testing.expectEqualSlices(u8, "0123456789abcdef", &q.element(.md5_checksums, main_c.checksum_idx).bytes);
    // as in the reference, sequences are not given to their files: no line maps
    try testing.expectEqual(@as(u64, 0), q.firstVoffFromSourceFileLineNum(main_c, 11));
    const util_h = q.sourceFileFromNormalPath("c:/src/util.h");
    try testing.expectEqual(@as(u64, 0x12345678), q.element(.timestamps, util_h.checksum_idx));
    try testing.expectEqualStrings(".data", q.stringFromIdx(q.element(.binary_sections, 3).name_string_idx));
}

test "rdi make: top-level info for an image" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var secs: model.BinarySectionList = .{};
    (try building.binarySectionListPush(arena, &secs)).* = .{ .name = ".text", .voff_first = 0x1000, .voff_opl = 0x5000 };
    (try building.binarySectionListPush(arena, &secs)).* = .{ .name = ".rdata", .voff_first = 0x5000, .voff_opl = 0x7400 };
    const info = loose.makeTopLevelInfo("app.exe", .x86_64, 0xabcd, secs, "rstd");
    try testing.expectEqual(format.Arch.x64, info.arch);
    try testing.expectEqual(@as(u64, 0x7400), info.voff_max);
    try testing.expectEqual(@as(u64, 0xabcd), info.exe_hash);
    try testing.expectEqualStrings("", info.exe_name);
    try testing.expectEqualStrings("rstd", info.producer_name);
}
