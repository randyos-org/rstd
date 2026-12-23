//! Tests: glyphs drawn in colors, alone and through the glyph cache, with
//! the test emoji font.

const std = @import("std");
const Sfnt = @import("../../../sfnt/Sfnt.zig");
const emoji_font = @import("../../../_test/emoji_font.zig");
const color = @import("../__root__.zig");
const GlyphCache = @import("../../GlyphCache.zig");
const RGBA = @import("../../../../color/__root__.zig").RGBA;

const testing = std.testing;
const G = emoji_font.G;

const gray: RGBA = .{ .r = 128, .g = 128, .b = 128, .a = 255 };

const Bitmap = struct {
    w: usize,
    h: usize,
    px: std.ArrayList(RGBA) = .empty,

    /// `g` at 10 pixels an em.
    fn of(sfnt: *const Sfnt, g: G) !Bitmap {
        var self: Bitmap = .{ .w = 0, .h = 0 };
        errdefer self.px.deinit(testing.allocator);
        const box = try color.glyphBitmap(testing.allocator, sfnt, &self.px, @fromBackingInt(@backingInt(g)), 0.01, gray) orelse return error.TestExpectedColors;
        self.w = box.width;
        self.h = box.height;
        try testing.expectEqual(@as(i16, 0), box.off_x);
        try testing.expectEqual(@as(i16, -10), box.off_y);
        return self;
    }

    fn at(self: Bitmap, x: usize, y: usize) [4]u8 {
        const c = self.px.items[y * self.w + x];
        return .{ c.r, c.g, c.b, c.a };
    }
};

test "color glyph: solid colors, a gradient over them and a blend" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });

    var grin: Bitmap = try .of(&sfnt, .grin);
    defer grin.px.deinit(testing.allocator);
    try testing.expectEqual([2]usize{ 10, 10 }, .{ grin.w, grin.h });
    try testing.expectEqual(emoji_font.colors[0], grin.at(7, 5));
    // green below, blue above
    const low = grin.at(2, 9);
    const high = grin.at(2, 0);
    try testing.expect(low[1] > 240 and low[2] < 100 and low[0] == 0);
    try testing.expect(high[2] > 240 and high[1] < 100 and high[0] == 0);

    var see_through: Bitmap = try .of(&sfnt, .one_keycap);
    defer see_through.px.deinit(testing.allocator);
    try testing.expectEqual(emoji_font.colors[4], see_through.at(4, 4));

    // the source's red where the backdrop is, nothing elsewhere
    var blended: Bitmap = try .of(&sfnt, .blended);
    defer blended.px.deinit(testing.allocator);
    try testing.expectEqual(emoji_font.colors[0], blended.at(2, 5));
    try testing.expectEqual(@as(u8, 0), blended.at(7, 5)[3]);

    // version 0: the text's color, and blue on its left half
    var layers: Bitmap = try .of(&sfnt, .square);
    defer layers.px.deinit(testing.allocator);
    try testing.expectEqual([4]u8{ 128, 128, 128, 255 }, layers.at(8, 3));
    try testing.expectEqual(emoji_font.colors[2], layers.at(1, 3));

    var none: std.ArrayList(RGBA) = .empty;
    try testing.expect(try color.glyphBitmap(testing.allocator, &sfnt, &none, @fromBackingInt(@backingInt(G.plain)), 0.01, gray) == null);
}

test "color glyph: placed on the glyph cache's page in its colors, others as coverage" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    var cache: GlyphCache = .init(.{ .page_size = 64, .padding = 2 });
    defer cache.deinit(testing.allocator);
    const man = try cache.add(testing.allocator, sfnt, @fromBackingInt(@backingInt(G.man)), 0.01, null);
    const plain = try cache.add(testing.allocator, sfnt, @fromBackingInt(@backingInt(G.plain)), 0.01, null);
    try testing.expect(man.colored and !plain.colored);
    try testing.expectEqual(@as(f32, 10), man.advance);
    try testing.expectEqual(man.page, plain.page);
    const page = man.page orelse return error.TestExpectedPage;
    try testing.expectEqual(RGBA{ .r = 255, .g = 0, .b = 0, .a = 255 }, page.getPixel(man.rect.x + 9, man.rect.y + 9));
    try testing.expectEqual(RGBA{ .r = 255, .g = 255, .b = 255, .a = 255 }, page.getPixel(plain.rect.x + 9, plain.rect.y + 9));
    try testing.expectEqual(@as(u8, 0), page.getPixel(man.rect.x + 10, man.rect.y).a);
}
