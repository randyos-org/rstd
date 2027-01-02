//! A TrueType writer (rstd N321): a font given as plain data, glyphs of
//! quadratic contours with their advances, code points and names, written
//! as the bytes of a `.ttf`. The tables and their assembly follow svg2ttf
//! (fontello/svg2ttf `lib/ttf.js`, MIT, Copyright (C) 2013-2015 by Vitaly
//! Puzrin): the directory sorted by tag, each table padded to four bytes
//! with its checksum, and `head`'s checkSumAdjustment. The same font gives
//! the same bytes.

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const types = @import("types.zig");
const glyf = @import("glyf.zig");
const cmap = @import("cmap.zig");
const name = @import("name.zig");
const post = @import("post.zig");
const metrics = @import("metrics.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;

pub const Point = types.Point;
pub const Glyph = types.Glyph;
pub const Names = types.Names;
pub const Font = types.Font;
pub const Box = types.Box;
pub const Error = types.Error;
pub const boxOf = glyf.boxOf;

/// `head`'s checkSumAdjustment makes the whole font's checksum this.
const checksum_magic: u32 = 0xB1B0AFBA;

/// The font's bytes, owned by the caller.
pub fn write(gpa: Allocator, font: Font) Error![]u8 {
    if (font.glyphs.len == 0) return error.NoGlyphs;
    if (font.glyphs.len > std.math.maxInt(u16)) return error.TooManyGlyphs;
    const map = try cmap.entries(gpa, font.glyphs);
    defer gpa.free(map);
    var outlines = try glyf.build(gpa, font.glyphs);
    defer outlines.deinit(gpa);
    const s = metrics.summarize(font, outlines.boxes, outlines.max_points, outlines.max_contours);

    // sorted by tag, as the directory must be
    const Table = struct { tag: *const [4]u8, data: List };
    var tables = [_]Table{
        .{ .tag = "OS/2", .data = try metrics.os2(gpa, font, s, map) },
        .{ .tag = "cmap", .data = .empty },
        .{ .tag = "glyf", .data = .empty },
        .{ .tag = "head", .data = .empty },
        .{ .tag = "hhea", .data = .empty },
        .{ .tag = "hmtx", .data = .empty },
        .{ .tag = "loca", .data = .empty },
        .{ .tag = "maxp", .data = .empty },
        .{ .tag = "name", .data = .empty },
        .{ .tag = "post", .data = .empty },
    };
    defer for (&tables) |*t| t.data.deinit(gpa);
    tables[1].data = try cmap.build(gpa, map);
    tables[2].data = outlines.glyf;
    outlines.glyf = .empty;
    tables[3].data = try metrics.head(gpa, font, s);
    tables[4].data = try metrics.hhea(gpa, font, s);
    tables[5].data = try metrics.hmtx(gpa, font, outlines.boxes);
    tables[6].data = outlines.loca;
    outlines.loca = .empty;
    tables[7].data = try metrics.maxp(gpa, font, s);
    tables[8].data = try name.build(gpa, font.names);
    tables[9].data = try post.build(gpa, font.glyphs);

    var out: List = .empty;
    errdefer out.deinit(gpa);
    const n: u16 = tables.len;
    const exp = std.math.log2_int(u16, n);
    const search_range: u16 = (@as(u16, 1) << exp) * 16;
    try bytes.appendIntBE(gpa, &out, u32, 0x00010000);
    try bytes.appendIntBE(gpa, &out, u16, n);
    try bytes.appendIntBE(gpa, &out, u16, search_range);
    try bytes.appendIntBE(gpa, &out, u16, exp);
    try bytes.appendIntBE(gpa, &out, u16, n * 16 - search_range);
    var offset: usize = 12 + 16 * tables.len;
    for (tables) |t| {
        try out.appendSlice(gpa, t.tag);
        try bytes.appendIntBE(gpa, &out, u32, checksum(t.data.items));
        try bytes.appendIntBE(gpa, &out, u32, std.math.cast(u32, offset) orelse return error.TableTooLarge);
        try bytes.appendIntBE(gpa, &out, u32, std.math.cast(u32, t.data.items.len) orelse return error.TableTooLarge);
        offset += std.mem.alignForward(usize, t.data.items.len, 4);
    }
    var head_at: usize = 0;
    for (tables) |t| {
        if (std.mem.eql(u8, t.tag, "head")) head_at = out.items.len;
        try out.appendSlice(gpa, t.data.items);
        while (out.items.len % 4 != 0) try out.append(gpa, 0);
    }
    bytes.setU32BE(out.items[head_at + 8 ..], checksum_magic -% checksum(out.items));
    return out.toOwnedSlice(gpa);
}

/// The sum of `data` as big-endian 32-bit words, the last padded with zeros.
pub fn checksum(data: []const u8) u32 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i < data.len) : (i += 4) {
        var word: [4]u8 = @splat(0);
        const n = @min(4, data.len - i);
        @memcpy(word[0..n], data[i..][0..n]);
        sum +%= std.mem.readInt(u32, &word, .big);
    }
    return sum;
}

test {
    _ = @import("_test/write.zig");
}
