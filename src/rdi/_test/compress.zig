//! Tests of LZB and of unpacking an RDI file's packed sections.

const std = @import("std");
const format = @import("../format.zig");
const parse_ = @import("../parse.zig");
const lzb = @import("../lzb.zig");
const decompress = @import("../decompress.zig");
const File = @import("file.zig").File;
const sample = @import("sample.zig");

const testing = std.testing;
const gpa = testing.allocator;

fn roundTrip(raw: []const u8) !usize {
    const table = try gpa.alloc(u16, 1 << lzb.default_table_size_bits);
    defer gpa.free(table);
    const comp = try gpa.alloc(u8, raw.len);
    defer gpa.free(comp);
    const len = lzb.encodeVeryFast(table, raw, comp);
    try testing.expect(len <= raw.len);
    const back = try gpa.alloc(u8, raw.len);
    defer gpa.free(back);
    try testing.expectEqual(len, try lzb.decode(comp[0..len], back));
    try testing.expectEqualSlices(u8, raw, back);
    return len;
}

test "rdi: lzb round trip" {
    try testing.expectEqual(@as(usize, 0), try roundTrip(""));
    try testing.expectEqual(@as(usize, 3), try roundTrip("abc"));

    // repetitive data shrinks a lot
    var rep: [20000]u8 = undefined;
    for (&rep, 0..) |*b, i| b.* = "the quick brown fox "[i % 20];
    try testing.expect(try roundTrip(&rep) < rep.len / 10);

    // noise does not shrink, and is stored as is
    var noise: [5000]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(27);
    prng.random().bytes(&noise);
    try testing.expectEqual(noise.len, try roundTrip(&noise));

    // a mix, with matches longer than the length escapes and far offsets
    var mix: [100000]u8 = undefined;
    prng.random().bytes(mix[0..40000]);
    @memcpy(mix[40000..80000], mix[0..40000]);
    @memset(mix[80000..], 7);
    _ = try roundTrip(&mix);
}

test "rdi: lzb refuses corrupt data" {
    var raw: [64]u8 = undefined;
    // longer than its output
    const long: [65]u8 = @splat(0);
    try testing.expectError(error.CorruptData, lzb.decode(&long, &raw));
    // a match reaching before the start
    try testing.expectError(error.CorruptData, lzb.decode(&.{ 0x01, 'a', 0x10, 0x00 }, &raw));
    // too short to fill its output
    try testing.expectError(error.CorruptData, lzb.decode(&.{0x0f}, &raw));
}

/// A Zstandard frame of one raw block holding `data` (under 256 bytes).
fn zstdRawFrame(out: []u8, data: []const u8) []u8 {
    std.mem.writeInt(u32, out[0..4], 0xFD2FB528, .little);
    out[4] = 0x20; // one segment, one byte of content size
    out[5] = @intCast(data.len);
    const block: u24 = 1 | (0 << 1) | (@as(u24, @intCast(data.len)) << 3);
    std.mem.writeInt(u24, out[6..9], block, .little);
    @memcpy(out[9..][0..data.len], data);
    return out[0 .. 9 + data.len];
}

test "rdi: packed sections unpack to the same lookups" {
    var f: File = .{};
    defer f.deinit(gpa);
    try sample.fill(gpa, &f);

    // LZB with the address delta and shuffle, as the maker packs them
    const table = try gpa.alloc(u16, 1 << lzb.default_table_size_bits);
    defer gpa.free(table);
    const kinds = [_]format.SectionKind{ .scope_vmap, .scope_voff_data, .string_data, .line_info_voffs };
    for (kinds) |kind| {
        const s = &f.sections[@backingInt(kind)];
        const raw = try gpa.dupe(u8, s.data.items);
        defer gpa.free(raw);
        const stride = decompress.addressStride(kind);
        if (stride != 0) {
            decompress.addressDelta(raw, stride, false);
            decompress.byteShuffle8(raw, false);
        }
        const comp = try gpa.alloc(u8, raw.len);
        defer gpa.free(comp);
        const len = lzb.encodeVeryFast(table, raw, comp);
        try f.putPacked(gpa, kind, .lzb, comp[0..len], raw.len);
    }
    // Zstandard
    {
        const s = &f.sections[@backingInt(format.SectionKind.unit_vmap)];
        const raw = try gpa.dupe(u8, s.data.items);
        defer gpa.free(raw);
        decompress.addressDelta(raw, 16, false);
        decompress.byteShuffle8(raw, false);
        var frame: [300]u8 = undefined;
        try f.putPacked(gpa, .unit_vmap, .zstd, zstdRawFrame(&frame, raw), raw.len);
    }

    const data = try f.bytes(gpa);
    defer gpa.free(data);
    const packed_file = try parse_.parse(data);
    try testing.expect(packed_file.hasCompressedSections());
    // still packed: the table reads as none
    try testing.expectEqual(@as(u64, 0), packed_file.table(.scope_vmap).len);

    const plain = try sample.bytes(gpa);
    defer gpa.free(plain);
    const unpacked = try packed_file.decompressAlloc(gpa);
    defer gpa.free(unpacked);
    // the size of the file never packed, its last section padded
    try testing.expectEqual(std.mem.alignForward(usize, plain.len, 8), unpacked.len);
    const p = try parse_.parse(unpacked);
    try testing.expect(!p.hasCompressedSections());
    const want = try parse_.parse(plain);
    inline for (.{ .scope_vmap, .scope_voff_data, .string_data, .line_info_voffs, .unit_vmap }) |kind| {
        try testing.expectEqualSlices(u8, want.table(kind).data, p.table(kind).data);
    }
    try testing.expectEqualStrings("helper", p.nameFromProcedure(p.procedureFromVoff(0x1150)));
    try testing.expectEqualStrings("unit_a", p.stringFromIdx(p.unitFromVoff(0x1050).unit_name_string_idx));
    try testing.expectEqual(@as(u32, 11), p.lineFromVoff(0x1012).line_num);
}

test "rdi: a damaged packed section is an error" {
    var f: File = .{};
    defer f.deinit(gpa);
    try sample.fill(gpa, &f);
    try f.putPacked(gpa, .string_data, .lzb, &.{ 0x0f, 0x00 }, 70);
    const data = try f.bytes(gpa);
    defer gpa.free(data);
    const p = try parse_.parse(data);
    try testing.expectError(error.DecompressionFailed, p.decompressAlloc(gpa));

    try f.putPacked(gpa, .string_data, @fromBackingInt(@as(u32, 7)), &.{ 1, 2, 3 }, 3);
    const unknown = try f.bytes(gpa);
    defer gpa.free(unknown);
    const q = try parse_.parse(unknown);
    try testing.expectError(error.UnknownEncoding, q.decompressAlloc(gpa));
}
