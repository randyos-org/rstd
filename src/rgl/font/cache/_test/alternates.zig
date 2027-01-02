//! Tests: runs with a font's contextual alternates, alone, in a line given
//! and in a list of fancy strings, and the lines kept between frames.

const std = @import("std");
const rstd = @import("rstd");
const font = rstd.rgl.font.cache;
const calt_font = @import("../../_test/calt_font.zig");
const fancy = @import("../../../drawlist/fancy.zig");

const testing = std.testing;
const on: font.RasterFlags = .{ .features = true };

/// Where each piece of `run` draws from its pen, in pixels.
fn offsets(run: font.Run, out: []f32) []f32 {
    for (run.pieces, 0..) |p, i| out[i] = p.offset.x;
    return out[0..run.pieces.len];
}

test "font cache: contextual alternates replace glyphs and keep the advances" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    var a: [8]f32 = undefined;
    var b: [8]f32 = undefined;

    const plain = try cache.runFromString(tag, 30, 0, 0, .{}, "mqj,");
    const shaped = try cache.runFromString(tag, 30, 0, 0, on, "mqj,");
    try testing.expectEqual(plain.dim, shaped.dim);
    for (plain.pieces, shaped.pieces) |p, s| {
        try testing.expectEqual(p.advance, s.advance);
        try testing.expectEqual(p.decode_size, s.decode_size);
    }
    // m and q moved left, j right, the comma as it is
    const x = offsets(plain, &a);
    const y = offsets(shaped, &b);
    try testing.expect(y[0] < x[0] and y[1] < x[1] and y[2] > x[2] and y[3] == x[3]);
    // measuring passes them over, and so does a run without the flag
    try testing.expectEqual(plain.dim, try cache.dimFromString(tag, 30, 0, 0, .{}, "mqj,"));
    try testing.expectEqualSlices(f32, x, offsets(try cache.runFromString(tag, 30, 0, 0, .{}, "mqj,"), &b));
}

test "font cache: contextual alternates look at the line around a string" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    var a: [8]f32 = undefined;
    var b: [8]f32 = undefined;

    // "q" alone stays; after "m" in "mqj," it moves left
    const whole = offsets(try cache.runFromString(tag, 30, 0, 0, on, "mqj,"), &a);
    const alone = offsets(try cache.runFromString(tag, 30, 0, 0, on, "q"), &b)[0];
    const in_line = try cache.runFromStringIn(tag, 30, 0, 0, on, "q", .{ .line = "mqj,", .start = 1 });
    try testing.expect(alone > whole[1]);
    try testing.expectEqual(whole[1], in_line.pieces[0].offset.x);
    // a line that does not hold the string is passed over
    const outside = try cache.runFromStringIn(tag, 30, 0, 0, on, "q", .{ .line = "mq", .start = 2 });
    try testing.expectEqual(alone, outside.pieces[0].offset.x);
    const elsewhere = try cache.runFromStringIn(tag, 30, 0, 0, on, "q", .{ .line = "mjj,", .start = 1 });
    try testing.expectEqual(alone, elsewhere.pieces[0].offset.x);

    // fancy strings of one font are one line
    var list: fancy.FStrList = .empty;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const p: fancy.FStrParams = .{ .font = tag, .raster_flags = on, .color = .{ .r = 1, .g = 1, .b = 1, .a = 1 }, .size = 30 };
    for ([_][]const u8{ "m", "qj", "," }) |s| try list.pushNew(arena, p, .{}, s);
    const runs = try fancy.frunsFromFstrs(arena, &cache, null, 0, &list);
    var got: std.ArrayList(f32) = .empty;
    for (runs.items.items) |r| for (r.run.pieces) |piece| try got.append(arena, piece.offset.x);
    try testing.expectEqualSlices(f32, whole, got.items);
}

test "font cache: lines shaped are kept for the frame after, then dropped" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    const face = cache.faceOf(tag);
    _ = try cache.runFromString(tag, 30, 0, 0, on, "mqj,");
    _ = try cache.runFromString(tag, 30, 0, 0, on, "x y");
    try testing.expectEqual(2, face.alternates.current.count());
    cache.frame();
    _ = try cache.runFromString(tag, 30, 0, 0, on, "mqj,");
    try testing.expectEqual(1, face.alternates.current.count());
    try testing.expectEqual(1, face.alternates.previous.count());
    cache.frame();
    cache.frame();
    try testing.expectEqual(0, face.alternates.current.count() + face.alternates.previous.count());
}

/// The width of each piece's glyph in its page, 0 for one that draws nothing.
fn widths(run: font.Run, out: []f32) []f32 {
    for (run.pieces, 0..) |p, i| out[i] = if (p.texture == null) 0 else p.subrect.max.x - p.subrect.min.x;
    return out[0..run.pieces.len];
}

test "font cache: a ligature is drawn at its first character, and every character keeps its advance" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    var a: [8]f32 = undefined;
    try testing.expectEqualSlices([4]u8, &.{"calt".*}, cache.features());
    try cache.setFeatures(&.{ "calt".*, "liga".* });

    const plain = try cache.runFromString(tag, 30, 0, 0, .{}, "a->b");
    const shaped = try cache.runFromString(tag, 30, 0, 0, on, "a->b");
    try testing.expectEqual(plain.pieces.len, shaped.pieces.len);
    try testing.expectEqual(plain.dim, shaped.dim);
    for (plain.pieces, shaped.pieces) |p, s| {
        try testing.expectEqual(p.advance, s.advance);
        try testing.expectEqual(p.decode_size, s.decode_size);
    }
    // the arrow across two characters at the hyphen, nothing at the >
    const w = widths(shaped, &a);
    const cell = plain.pieces[1].advance;
    try testing.expect(w[1] > cell and w[2] == 0);
    try testing.expectEqual(plain.dim, try cache.dimFromString(tag, 30, 0, 0, .{}, "a->b"));

    // in a terminal's cells the ligature keeps its width
    const cells: font.RasterFlags = .{ .features = true, .max_advance = @intFromFloat(cell) };
    try testing.expectEqual(w[1], widths(try cache.runFromString(tag, 30, 0, 0, cells, "a->b"), &a)[1]);

    // across two strings of a line, the first draws it
    const first = try cache.runFromStringIn(tag, 30, 0, 0, on, "a-", .{ .line = "a->b", .start = 0 });
    const second = try cache.runFromStringIn(tag, 30, 0, 0, on, ">b", .{ .line = "a->b", .start = 2 });
    try testing.expectEqual(w[1], widths(first, &a)[1]);
    try testing.expect(second.pieces[0].texture == null);

    // features set again drop the lines shaped before
    try cache.setFeatures(&.{});
    try testing.expectEqual(0, cache.faceOf(tag).alternates.current.count());
    const none = try cache.runFromString(tag, 30, 0, 0, on, "a->b");
    try testing.expect(widths(none, &a)[1] <= cell and none.pieces[2].texture != null);
}

test "font cache: the glyphs a ligature is split into go to its characters in turn" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    var a: [8]f32 = undefined;
    try cache.setFeatures(&.{"ss03".*});
    const plain = try cache.runFromString(tag, 30, 0, 0, .{}, "a==b");
    const shaped = try cache.runFromString(tag, 30, 0, 0, on, "a==b");
    // the wide == at the first =, the space at the second
    const w = widths(shaped, &a);
    try testing.expect(w[1] > plain.pieces[1].advance and w[2] == 0);
    try testing.expectEqual(plain.dim, shaped.dim);
}
