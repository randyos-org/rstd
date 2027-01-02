//! Tests: fonts written and read back by `Sfnt`.

const std = @import("std");
const rstd = @import("rstd");
const write = rstd.rgl.font.sfnt.write;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;

const testing = std.testing;
const Point = write.Point;

const square = [_]Point{ .{ .x = 100, .y = 0 }, .{ .x = 900, .y = 0 }, .{ .x = 900, .y = 800 }, .{ .x = 100, .y = 800 } };
// a drop: two quadratic curves through off-curve points, one of them past a byte's range
const drop = [_]Point{ .{ .x = 500, .y = -100 }, .{ .x = 950, .y = -100, .on_curve = false }, .{ .x = 500, .y = 700 }, .{ .x = 50, .y = -100, .on_curve = false } };
const square_contours = [_][]const Point{&square};
const drop_contours = [_][]const Point{&drop};

fn testFont(list: []const write.Glyph) write.Font {
    return .{
        .names = .{ .family = "Test Icons", .unique = "Test Icons:1.0", .full = "Test Icons", .version = "Version 1.0", .postscript = "TestIcons", .copyright = "Glyphs by nobody" },
        .units_per_em = 1000,
        .ascent = 800,
        .descent = -200,
        .date = 3_000_000_000,
        .glyphs = list,
    };
}

const glyphs = [_]write.Glyph{
    .{ .name = ".notdef", .advance = 1000 },
    .{ .name = "square", .advance = 1000, .contours = &square_contours, .codepoints = &.{ 'A', 0xE000 } },
    .{ .name = "drop", .advance = 1000, .contours = &drop_contours, .codepoints = &.{ 'B', 0x1F600 } },
    .{ .name = "space", .advance = 500, .codepoints = &.{' '} },
};

test "sfnt.write: a font read back by Sfnt" {
    const data = try write.write(testing.allocator, testFont(&glyphs));
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    try testing.expectEqual(@as(u16, 1000), sfnt.head.?.unitsPerEm());
    try testing.expectEqual(@as(u16, 4), sfnt.maxp.?.numGlyphs());
    const vm = sfnt.verticalMetrics();
    try testing.expectEqual(@as(i16, 800), vm.ascender);
    try testing.expectEqual(@as(i16, -200), vm.descender);
    // every code point, through the subtable the reader prefers (format 12) and format 4
    const cps = [_]struct { u32, u16 }{ .{ 'A', 1 }, .{ 0xE000, 1 }, .{ 'B', 2 }, .{ 0x1F600, 2 }, .{ ' ', 3 } };
    for (cps) |c| try testing.expectEqual(c[1], @backingInt(sfnt.getGlyphIndex(c[0]) orelse return error.TestExpectedGlyph));
    try testing.expectEqual(@as(?@TypeOf(sfnt.getGlyphIndex(0).?), null), sfnt.getGlyphIndex('C'));
    const cmap = sfnt.cmap.?;
    const bmp = try cmap.getSubtable(cmap.findUnicodeBmpRecord().?, true);
    for (cps) |c| {
        const want: u16 = if (c[0] > 0xFFFF) 0 else c[1];
        try testing.expectEqual(want, @backingInt(bmp.getGlyphIndex(c[0])));
    }
    // outlines, boxes and advances
    const box = sfnt.getGlyphBoundingBox(@fromBackingInt(2)).?;
    try testing.expectEqual(@as(i32, 50), box.x_min);
    try testing.expectEqual(@as(i32, -100), box.y_min);
    try testing.expectEqual(@as(i32, 950), box.x_max);
    try testing.expectEqual(@as(i32, 700), box.y_max);
    try testing.expectEqual(@as(u16, 500), sfnt.hmtx.?.getMetrics(@fromBackingInt(3)).advance_width);
    try testing.expectEqual(@as(i16, 100), sfnt.hmtx.?.getMetrics(@fromBackingInt(1)).left_side_bearing);
    const sq = try sfnt.glyphShape(testing.allocator, @fromBackingInt(1));
    defer testing.allocator.free(sq);
    try expectPoints(sq, &square);
    const dr = try sfnt.glyphShape(testing.allocator, @fromBackingInt(2));
    defer testing.allocator.free(dr);
    try expectPoints(dr, &drop);
    const none = try sfnt.glyphShape(testing.allocator, @fromBackingInt(3));
    defer testing.allocator.free(none);
    try testing.expectEqual(@as(usize, 0), none.len);
}

/// The vertices end at the contour's on-curve points and pass through its
/// off-curve ones as controls.
fn expectPoints(vs: []const @import("../../aux_types.zig").Vertex, points: []const Point) !void {
    var i: usize = 0;
    for (vs) |v| {
        if (v.type == .vcurve) {
            const c = points[i % points.len];
            try testing.expect(!c.on_curve);
            try testing.expectEqual(c.x, v.cx);
            try testing.expectEqual(c.y, v.cy);
            i += 1;
        }
        const p = points[i % points.len];
        try testing.expect(p.on_curve);
        try testing.expectEqual(p.x, v.x);
        try testing.expectEqual(p.y, v.y);
        i += 1;
    }
    try testing.expectEqual(points.len + 1, i);
}

test "sfnt.write: names and glyph names" {
    const data = try write.write(testing.allocator, testFont(&glyphs));
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const names = sfnt.name.?;
    var found: usize = 0;
    for (0..names.count()) |i| {
        const r = names.getNameRecord(i);
        if (r.name_id != 1) continue;
        const raw = names.getRawString(r).?;
        const want = "Test Icons";
        try testing.expectEqual(want.len * 2, raw.len);
        for (want, 0..) |c, j| try testing.expectEqual(c, raw[2 * j + 1]);
        found += 1;
    }
    try testing.expectEqual(@as(usize, 1), found);
    const p = sfnt.post.?;
    try testing.expectEqual(@as(u16, 4), p.numGlyphs());
    try testing.expectEqual(@as(u16, 0), p.getGlyphNameIndex(0));
    try testing.expectEqual(@as(u16, 259), p.getGlyphNameIndex(2));
    try testing.expectEqualSlices(u8, "\x06square\x04drop\x05space", p.stringData());
}

test "sfnt.write: the checksums hold and the same font gives the same bytes" {
    const a = try write.write(testing.allocator, testFont(&glyphs));
    defer testing.allocator.free(a);
    const b = try write.write(testing.allocator, testFont(&glyphs));
    defer testing.allocator.free(b);
    try testing.expectEqualSlices(u8, a, b);
    try testing.expectEqual(@as(u32, 0xB1B0AFBA), write.checksum(a));
    // each table's record holds its checksum
    const n = std.mem.readInt(u16, a[4..6], .big);
    for (0..n) |i| {
        const rec = a[12 + 16 * i ..][0..16];
        const off = std.mem.readInt(u32, rec[8..12], .big);
        const len = std.mem.readInt(u32, rec[12..16], .big);
        if (std.mem.eql(u8, rec[0..4], "head")) continue;
        try testing.expectEqual(std.mem.readInt(u32, rec[4..8], .big), write.checksum(a[off..][0..len]));
    }
}

test "sfnt.write: what TrueType cannot hold is an error" {
    const twice = [_]write.Glyph{ glyphs[0], glyphs[1], .{ .name = "again", .advance = 1, .codepoints = &.{'A'} } };
    try testing.expectError(error.CodepointTwice, write.write(testing.allocator, testFont(&twice)));
    const mapped = [_]write.Glyph{.{ .name = ".notdef", .advance = 1, .codepoints = &.{'A'} }};
    try testing.expectError(error.MissingGlyphMapped, write.write(testing.allocator, testFont(&mapped)));
    const bad_name = [_]write.Glyph{ glyphs[0], .{ .name = "a b", .advance = 1 } };
    try testing.expectError(error.GlyphNameInvalid, write.write(testing.allocator, testFont(&bad_name)));
    const far = [_]Point{ .{ .x = -30000, .y = 0 }, .{ .x = 30000, .y = 0 }, .{ .x = 0, .y = 10 } };
    const far_contours = [_][]const Point{&far};
    const wide = [_]write.Glyph{ glyphs[0], .{ .name = "wide", .advance = 1, .contours = &far_contours } };
    try testing.expectError(error.CoordinateOutOfRange, write.write(testing.allocator, testFont(&wide)));
    try testing.expectError(error.NoGlyphs, write.write(testing.allocator, testFont(&.{})));
}
