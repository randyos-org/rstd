//! Tests: characters a font has no glyph for, drawn with the system's
//! fallback fonts.

const std = @import("std");
const font = @import("../__root__.zig");
const fonts = @import("fonts.zig");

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
