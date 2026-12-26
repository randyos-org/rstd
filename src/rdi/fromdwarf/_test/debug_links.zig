//! An image whose debug information is in a file of its own.

const std = @import("std");
const bins = @import("rstd_test_bins");
const dwarf = @import("../../../dwarf/__root__.zig");
const fromdwarf = @import("../__root__.zig");
const pe = @import("../../../pe/__root__.zig");
const common = @import("common.zig");
const model = @import("../../make/model.zig");
const rdi = @import("../../__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;

/// The bytes of section `i`'s header.
fn headerOf(image: []u8, info: *const pe.BinInfo, i: usize) !*align(1) pe.coff.SectionHeader {
    const at = std.mem.find(u8, image, std.mem.asBytes(&info.sections[i])) orelse return error.NoHeader;
    return @ptrCast(image[at..][0..@sizeOf(pe.coff.SectionHeader)]);
}

test "rdi fromdwarf: an image and its debug file convert as the whole does" {
    // where the sections are in the file differs
    const subsets = model.subset_flag_all & ~model.Subset.binary_sections.flag();
    for (common.programs) |prog| {
        var info: pe.BinInfo = try .init(gpa, prog.image);
        defer info.deinit(gpa);
        const stripped = try gpa.dupe(u8, prog.image);
        defer gpa.free(stripped);
        const debug = try gpa.dupe(u8, prog.image);
        defer gpa.free(debug);
        for (info.sections, 0..) |*s, i| {
            const gone = std.mem.startsWith(u8, info.sectionName(prog.image, i), ".debug_");
            const from = if (gone) stripped else debug;
            const h = try headerOf(from, &info, i);
            h.size_of_raw_data = 0;
            h.pointer_to_raw_data = 0;
            @memset(from[s.pointer_to_raw_data..][0..s.size_of_raw_data], 0);
        }
        try testing.expect(!try fromdwarf.hasDwarf(gpa, stripped));
        try testing.expect(try fromdwarf.hasDwarf(gpa, debug));
        const got = try fromdwarf.toFile(gpa, .{ .exe_data = stripped, .debug_data = debug, .deterministic = true, .subset_flags = subsets });
        defer gpa.free(got);
        const want = try fromdwarf.toFile(gpa, .{ .exe_data = prog.image, .deterministic = true, .subset_flags = subsets });
        defer gpa.free(want);
        // and the image's hash
        const hash = std.mem.find(u8, want, std.mem.asBytes(&(try rdi.parse(want)).element(.top_level_info, 0).exe_hash)) orelse return error.NoHash;
        @memcpy(got[hash..][0..8], want[hash..][0..8]);
        try testing.expectEqualSlices(u8, want, got);
    }
}

test "rdi fromdwarf: the debug file an image names" {
    const image = try gpa.dupe(u8, bins.dwarf5_c_image);
    defer gpa.free(image);
    try testing.expectEqual(null, try dwarf.debug_link.ofImage(gpa, image));
    var info: pe.BinInfo = try .init(gpa, image);
    defer info.deinit(gpa);
    // a section of the image's made the one
    const taken = ".debug_str_offsets";
    const strings = info.string_table_range.of(image);
    const i = pe.coff.sectionByName(strings, info.sections, taken) orelse return error.NoSection;
    const at = std.mem.find(u8, strings, taken ++ "\x00") orelse return error.NoSection;
    @memcpy(image[@intCast(info.string_table_range.min + at)..][0..15], dwarf.debug_link.section_name ++ "\x00");
    const content = "prog.debug\x00\x00\x01\x02\x03\x04";
    @memcpy(image[info.sections[i].pointer_to_raw_data..][0..content.len], content);
    const link = try dwarf.debug_link.ofImage(gpa, image) orelse return error.NoLink;
    try testing.expectEqualStrings("prog.debug", link.name);
    try testing.expectEqual(0x04030201, link.crc);
}
