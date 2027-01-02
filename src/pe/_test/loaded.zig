//! Tests: a test program's image read as it would be in memory.

const std = @import("std");
const rstd = @import("rstd");
const bins = @import("rstd_test_bins");
const pe = rstd.pe;

const testing = std.testing;
const gpa = testing.allocator;

test "pe: a loaded image's code and headers are its file's" {
    const data = bins.prog_c_image;
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    var buf: [64]u8 = undefined;
    try testing.expectEqual(64, pe.loaded.read(&info, data, info.image_base, 0, &buf));
    try testing.expectEqualStrings("MZ", buf[0..2]);
    try testing.expectEqual(64, pe.loaded.read(&info, data, info.image_base, info.entry_point, &buf));
    const foff: usize = @intCast(info.foffFromVoff(info.entry_point));
    try testing.expectEqualSlices(u8, data[foff..][0..64], &buf);
}

test "pe: a loaded image's writable data and imports are not its file's to say" {
    const data = bins.prog_c_image;
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    var buf: [8]u8 = undefined;
    var written: usize = 0;
    for (info.sections) |s| {
        if (!s.flags.MEM_WRITE) continue;
        written += 1;
        try testing.expectEqual(0, pe.loaded.read(&info, data, info.image_base, s.virtual_address, &buf));
    }
    try testing.expect(written != 0);
    const iat = info.data_dir_vranges[@backingInt(pe.DataDirectoryIndex.import_addr)];
    try testing.expect(iat.len() != 0);
    try testing.expectEqual(0, pe.loaded.read(&info, data, info.image_base, iat.min, &buf));
    try testing.expectEqual(0, pe.loaded.read(&info, data, info.image_base, info.image_size, &buf));
}

test "pe: a loaded image's addresses follow its base" {
    const data = bins.prog_c_image;
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    var it: pe.tls.BaseRelocIterator = .{ .raw = try info.directory(data, .base_reloc) };
    var found: usize = 0;
    while (it.next()) |block| for (0..block.count()) |i| {
        const reloc = block.entry(i);
        if (reloc >> 12 != pe.format.BaseRelocKind.dir64) continue;
        const voff = @as(u64, block.page_virt_off) + (reloc & 0x0fff);
        var plain: [8]u8 = undefined;
        if (pe.loaded.read(&info, data, info.image_base, voff, &plain) != 8) continue;
        var moved: [8]u8 = undefined;
        try testing.expectEqual(8, pe.loaded.read(&info, data, info.image_base + 0x7_0000, voff, &moved));
        const want = std.mem.readInt(u64, &plain, .little) + 0x7_0000;
        try testing.expectEqual(want, std.mem.readInt(u64, &moved, .little));
        // read from its middle on
        var part: [3]u8 = undefined;
        try testing.expectEqual(3, pe.loaded.read(&info, data, info.image_base + 0x7_0000, voff + 2, &part));
        try testing.expectEqualSlices(u8, moved[2..5], &part);
        found += 1;
    };
    try testing.expect(found != 0);
}
