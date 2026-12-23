//! Tests: a composite font draws its parts with their sources' glyphs, at
//! the same em, their em boxes' middles on the composite's.

const std = @import("std");
const font = @import("../__root__.zig");
const fonts = @import("fonts.zig");

const testing = std.testing;

test "font cache: a composite font takes a part's glyph from its source" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const base = try fonts.open(&cache, fonts.consolas);
    const other = try fonts.open(&cache, fonts.segoe);
    const tag = try cache.tagFromComposite(base, &.{
        .{ .codepoint = 'X', .font = other, .source = 'W' },
        .{ .codepoint = 0xE000, .font = other, .source = 'A' },
    });
    try testing.expect(tag != base);
    try testing.expectEqual(cache.metrics(base, 14), cache.metrics(tag, 14));

    const size = 14;
    const em_px = font.emPixels(size);
    const b = cache.faceOf(base);
    const o = cache.faceOf(other);
    const rise: i32 = @intFromFloat(@round((b.emMiddle() - o.emMiddle()) * em_px));
    const mixed = try cache.runFromString(tag, size, 0, 0, .{}, "aX\u{E000}");
    const own = try cache.runFromString(other, size, 0, 0, .{}, "WA");
    const plain = try cache.runFromString(base, size, 0, 0, .{}, "a");
    try testing.expectEqual(@as(usize, 3), mixed.pieces.len);
    // a codepoint that is no part is the base font's
    try testing.expectEqual(plain.pieces[0].advance, mixed.pieces[0].advance);
    try testing.expectEqual(plain.pieces[0].offset, mixed.pieces[0].offset);
    for (mixed.pieces[1..], own.pieces) |m, s| {
        try testing.expectEqual(s.advance, m.advance);
        try testing.expectEqual(s.offset.x, m.offset.x);
        try testing.expectEqual(s.offset.y - @as(f32, @floatFromInt(rise)), m.offset.y);
        try testing.expectEqual(s.subrect.size(), m.subrect.size());
    }
}

test "font cache: a composite font names each codepoint once" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const base = try fonts.open(&cache, fonts.consolas);
    try testing.expectError(error.DuplicateCodepoint, cache.tagFromComposite(base, &.{
        .{ .codepoint = 'X', .font = base, .source = 'W' },
        .{ .codepoint = 'X', .font = base, .source = 'A' },
    }));
    // no parts is the base font again, under a new tag
    const tag = try cache.tagFromComposite(base, &.{});
    const a = try cache.runFromString(base, 12, 0, 0, .{}, "W");
    const b = try cache.runFromString(tag, 12, 0, 0, .{}, "W");
    try testing.expectEqual(a.pieces[0].advance, b.pieces[0].advance);
    try testing.expectEqual(a.pieces[0].offset, b.pieces[0].offset);
}
