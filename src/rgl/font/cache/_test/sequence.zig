//! Tests: an emoji of several characters as one glyph of a run.

const std = @import("std");
const rstd = @import("rstd");
const font = rstd.rgl.font.cache;
const fonts = @import("fonts.zig");
const emoji_font = @import("../../_test/emoji_font.zig");

const testing = std.testing;

fn expectSizes(run: font.Run, want: []const u16) !void {
    try testing.expectEqual(want.len, run.pieces.len);
    for (want, run.pieces) |w, p| try testing.expectEqual(w, p.decode_size);
}

test "font cache: a sequence the font has a ligature for is one piece" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);

    const man = (try cache.runFromString(tag, 12, 0, 0, .{}, "\u{1F468}")).pieces[0];
    // a family, a toned man, a flag, a keycap with its selector, a man
    const run = try cache.runFromString(tag, 12, 0, 0, .{}, "\u{1F468}\u{200D}\u{1F466}\u{1F468}\u{1F3FD}\u{1F1E6}\u{1F1E7}1\u{FE0F}\u{20E3}\u{1F468}");
    try expectSizes(run, &.{ 11, 8, 8, 7, 4 });
    for (run.pieces, 0..) |p, i| {
        try testing.expect(p.colored);
        try testing.expectEqual(man.advance, p.advance);
        // one place on the page each, the last the man alone's
        for (run.pieces[0..i]) |q| try testing.expect(!std.meta.eql(p.subrect, q.subrect));
    }
    try testing.expectEqual(man.subrect, run.pieces[4].subrect);
    try testing.expectEqual(5 * man.advance, run.dim.x);
    // measured by piece: no place within the family
    try testing.expectEqual(0, try cache.charPosFromX(tag, 12, 0, 0, .{}, "\u{1F468}\u{200D}\u{1F466}", man.advance * 0.4));
    try testing.expectEqual(11, try cache.charPosFromX(tag, 12, 0, 0, .{}, "\u{1F468}\u{200D}\u{1F466}", man.advance * 0.6));
    const text = "\u{1F468}\u{200D}\u{1F466}\u{1F468}";
    for ([_]usize{ 0, 4, 7, 11, 15, 99 }, [_]f32{ 0, 0, 0, 1, 2, 2 }, [_]bool{ false, true, true, false, false, false }) |pos, advances, inside| {
        const place = try cache.placeOf(tag, 12, 0, 0, .{}, text, pos);
        try testing.expectEqual(advances * man.advance, place.x);
        try testing.expectEqual(inside, place.inside);
    }
}

test "font cache: a sequence without a ligature is its characters, without what draws nothing" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    // two boys joined, then a boy and a tone
    try expectSizes(try cache.runFromString(tag, 12, 0, 0, .{}, "\u{1F466}\u{200D}\u{1F466}"), &.{ 7, 4 });
    try expectSizes(try cache.runFromString(tag, 12, 0, 0, .{}, "\u{1F466}\u{1F3FD}"), &.{ 4, 4 });
    // part of it has one: the toned man, then the boy
    try expectSizes(try cache.runFromString(tag, 12, 0, 0, .{}, "\u{1F468}\u{1F3FD}\u{200D}\u{1F466}"), &.{ 11, 4 });
    // no font has the ideograph: the missing glyph, the selector counted with it
    try expectSizes(try cache.runFromString(tag, 12, 0, 0, .{}, "\u{4E00}\u{FE0F}"), &.{6});
}

test "font cache: a glyph wider than asked is drawn smaller, as are several for one emoji" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    // a square of 16 pixels, in 10
    const flags: font.RasterFlags = .{ .max_advance = 10 };
    for ([_][]const u8{ "\u{1F468}", "\u{1F468}\u{200D}\u{1F466}", "\u{2714}" }) |s| {
        const run = try cache.runFromString(tag, 12, 0, 0, flags, s);
        try testing.expectEqual(10, run.dim.x);
        try testing.expectEqual(10, run.pieces[0].subrect.size().x);
    }
    try testing.expectEqual(10, (try cache.runFromString(tag, 12, 0, 0, flags, "\u{1F466}\u{200D}\u{1F466}")).dim.x);
    // one that fits is as without
    try testing.expectEqual(16, (try cache.runFromString(tag, 12, 0, 0, .{ .max_advance = 16 }, "\u{1F468}")).dim.x);
}

test "font cache: a font without the emoji takes the system's for the whole sequence" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);
    cache.useSystemFallback(testing.io) catch return error.SkipZigTest;
    const flag = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    const run = try cache.runFromString(tag, 11, 0, 0, .{}, "a" ++ flag ++ "b");
    var bytes: usize = 0;
    for (run.pieces) |p| bytes += p.decode_size;
    try testing.expectEqual(flag.len + 2, bytes);
    try testing.expect(run.pieces.len <= 5);
}
