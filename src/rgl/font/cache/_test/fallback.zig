//! Tests: characters a font has no glyph for, drawn with the fallback fonts
//! set, then the system's.

const std = @import("std");
const rstd = @import("rstd");
const font = rstd.rgl.font.cache;
const fonts = @import("fonts.zig");
const emoji_font = @import("../../_test/emoji_font.zig");
const write = rstd.rgl.font.sfnt.write;

const testing = std.testing;

test "font cache: what a font lacks is the system's fallback glyph, else its missing glyph" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);
    // a CJK ideograph, kana, Hangul and an emoji; Consolas has none
    const lacking = [_][]const u8{ "\u{4E00}", "\u{3042}", "\u{D55C}", "\u{1F600}" };
    const box = (try cache.runFromString(tag, 11, 0, 0, .{}, lacking[0])).pieces[0];
    for (lacking) |s| {
        const p = (try cache.runFromString(tag, 11, 0, 0, .{}, s)).pieces[0];
        try testing.expectEqual(box.subrect.size(), p.subrect.size());
        try testing.expectEqual(box.advance, p.advance);
    }

    cache.useSystemFallback(testing.io) catch return error.SkipZigTest;
    const a = (try cache.runFromString(tag, 11, 0, 0, .{}, "a")).pieces[0];
    for (lacking, [_]u21{ 0x4E00, 0x3042, 0xD55C, 0x1F600 }) |s, cp| {
        const run = try cache.runFromString(tag, 11, 0, 0, .{}, s);
        const p = run.pieces[0];
        try testing.expect(p.texture != null);
        // wider than a Latin letter
        try testing.expect(p.advance > a.advance);
        // the text's own font still gives the line's height
        try testing.expectEqual(cache.metrics(tag, 11).ascent, run.ascent);
        try testing.expect(!cache.hasGlyph(tag, cp));
    }
    try testing.expect(cache.hasGlyph(tag, 'a'));
    // a private character no font has: the missing glyph
    const none = (try cache.runFromString(tag, 11, 0, 0, .{}, "\u{10FFFD}")).pieces[0];
    const bad = (try cache.runFromString(tag, 11, 0, 0, .{}, "\xff")).pieces[0];
    try testing.expectEqual(bad.advance, none.advance);
    try testing.expectEqual(bad.subrect.size(), none.subrect.size());
}

/// A font of one square glyph, `width` of 1000 units wide, for `codepoints`.
fn boxFont(name: []const u8, width: i16, codepoints: []const u21) ![]u8 {
    const box = [_]write.Point{ .{ .x = 0, .y = 0 }, .{ .x = width, .y = 0 }, .{ .x = width, .y = 700 }, .{ .x = 0, .y = 700 } };
    return write.write(testing.allocator, .{
        .names = .{ .family = name, .unique = name, .full = name, .version = "Version 1.0", .postscript = name },
        .ascent = 750,
        .descent = 250,
        .glyphs = &.{
            .{ .name = ".notdef", .advance = 300, .contours = &.{}, .codepoints = &.{} },
            .{ .name = "box", .advance = @intCast(width), .contours = &.{&box}, .codepoints = codepoints },
        },
    });
}

test "font cache: fallback fonts in the order set, the text's own first" {
    const latin = try boxFont("Latin", 500, &.{'a'});
    defer testing.allocator.free(latin);
    const first = try boxFont("First", 800, &.{ 'a', 'b', 0x2764 });
    defer testing.allocator.free(first);
    const second = try boxFont("Second", 900, &.{ 'b', 'c' });
    defer testing.allocator.free(second);
    const emoji = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(emoji);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(latin);
    const a = try cache.tagFromData(first);
    const b = try cache.tagFromData(second);
    const e = try cache.tagFromData(emoji);

    // 100 pixels an em
    const Advances = struct {
        fn of(c: *font.Cache, t: font.Tag, s: []const u8) !f32 {
            return (try c.runFromString(t, 75, 0, 0, .{}, s)).dim.x;
        }
    };
    try testing.expectEqual(30, try Advances.of(&cache, tag, "b"));
    try cache.setFallbacks(&.{ a, b });
    for ([_][]const u8{ "a", "b", "c", "d" }, [_]f32{ 50, 80, 90, 30 }) |s, want| try testing.expectEqual(want, try Advances.of(&cache, tag, s));
    try cache.setFallbacks(&.{ b, a });
    try testing.expectEqual(90, try Advances.of(&cache, tag, "b"));

    // a heart is text: in colors only by a selector, or where nothing else has it
    try cache.setFallbacks(&.{ e, a });
    for ([_][]const u8{ "\u{1F468}", "\u{2764}", "\u{2764}\u{FE0F}", "\u{2764}\u{FE0E}" }, [_]bool{ true, false, true, false }) |s, colored| {
        try testing.expectEqual(colored, (try cache.runFromString(tag, 75, 0, 0, .{}, s)).pieces[0].colored);
    }
    try cache.setFallbacks(&.{e});
    try testing.expect((try cache.runFromString(tag, 75, 0, 0, .{}, "\u{2764}")).pieces[0].colored);
    // by its outline where the emoji font has one
    for ([_][]const u8{ "\u{2665}", "\u{2665}\u{FE0E}", "\u{2665}\u{FE0F}" }, [_]bool{ false, false, true }) |s, colored| {
        try testing.expectEqual(colored, (try cache.runFromString(tag, 75, 0, 0, .{}, s)).pieces[0].colored);
    }
    try cache.setFallbacks(&.{});
    try testing.expectEqual(30, try Advances.of(&cache, tag, "\u{1F468}"));
}
