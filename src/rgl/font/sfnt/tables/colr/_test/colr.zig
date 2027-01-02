//! Tests: `COLR` and `CPAL` read, from the test emoji font and bytes given
//! wrong.

const std = @import("std");
const rstd = @import("rstd");
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const emoji_font = @import("../../../../_test/emoji_font.zig");
const ColrTable = @import("../ColrTable.zig");
const paint = @import("../paint.zig");

const testing = std.testing;
const G = emoji_font.G;

test "colr: a version 1 glyph's paints, their colors and its clip box" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const colr = sfnt.colr orelse return error.TestExpectedTable;
    const cpal = sfnt.cpal orelse return error.TestExpectedTable;

    const root = try colr.root(@fromBackingInt(@backingInt(G.grin))) orelse return error.TestExpectedGlyph;
    const layers = (try colr.paintAt(root.paint)).layers;
    try testing.expectEqual(@as(u8, 2), layers.count);
    const first = (try colr.paintAt(try colr.layerPaint(0))).glyph;
    try testing.expectEqual(@backingInt(G.square), @backingInt(first.glyph));
    const solid = (try colr.paintAt(first.paint)).solid;
    try testing.expectEqual(@as(f64, 1), solid.alpha);
    const red = cpal.color(0, solid.palette_index) orelse return error.TestExpectedColor;
    try testing.expectEqual(emoji_font.colors[0], [4]u8{ red.r, red.g, red.b, red.a });
    try testing.expectEqual(@as(@TypeOf(cpal.color(0, 0)), null), cpal.color(0, emoji_font.colors.len));
    try testing.expectEqual(@as(@TypeOf(cpal.color(0, 0)), null), cpal.color(1, 0));

    const second = (try colr.paintAt(try colr.layerPaint(1))).glyph;
    const moved = (try colr.paintAt(second.paint)).transform;
    try testing.expectEqual(@Vector(2, f64){ 0, 500 }, moved.m.apply(.{ 0, 0 }));
    const linear = (try colr.paintAt(moved.paint)).linear;
    try testing.expectEqual(paint.Extend.pad, linear.line.extend);
    try testing.expectEqual(@as(u16, 2), linear.line.count);
    try testing.expectEqual(@as(f64, 1), (try linear.line.stop(1)).offset);
    try testing.expectError(error.PaintInvalid, colr.layerPaint(2));

    const box = try colr.clipBox(@fromBackingInt(@backingInt(G.man))) orelse return error.TestExpectedBox;
    try testing.expectEqual(@as(f64, 1000), box.x_max);
    try testing.expectEqual(@as(?ColrTable.ClipBox, null), try colr.clipBox(@fromBackingInt(@backingInt(G.boy))));
}

test "colr: a version 0 glyph's layers, and none for a glyph not in colors" {
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const colr = sfnt.colr orelse return error.TestExpectedTable;
    const root = try colr.root(@fromBackingInt(@backingInt(G.square))) orelse return error.TestExpectedGlyph;
    try testing.expectEqual(@as(u16, 2), root.layers.count);
    try testing.expectEqual(@as(u16, paint.Color.foreground), (try colr.layer(0)).palette_index);
    try testing.expectEqual(@backingInt(G.half), @backingInt((try colr.layer(1)).glyph));
    try testing.expectError(error.PaintInvalid, colr.layer(2));
    try testing.expectEqual(@as(?ColrTable.Root, null), try colr.root(@fromBackingInt(@backingInt(G.plain))));
}

test "colr: every transform's matrix" {
    const F = struct {
        fn at(data: []const u8, x: f64, y: f64) !@Vector(2, f64) {
            return (try paint.read(.{ .data = data }, 0)).transform.m.apply(.{ x, y });
        }
        fn near(want: @Vector(2, f64), got: @Vector(2, f64)) !void {
            inline for (0..2) |i| try testing.expectApproxEqAbs(want[i], got[i], 1e-9);
        }
    };
    const one = "\x40\x00"; // 1 in F2DOT14, or half a turn
    const half = "\x20\x00";
    const quarter = "\x10\x00";
    const c = "\x00\x0A\x00\x14"; // (10, 20)
    try F.near(.{ 11, 23 }, try F.at("\x0E\x00\x00\x00" ++ c, 1, 3));
    try F.near(.{ 0.5, 3 }, try F.at("\x10\x00\x00\x00" ++ half ++ one, 1, 3));
    try F.near(.{ 5.5, 3 }, try F.at("\x12\x00\x00\x00" ++ half ++ one ++ c, 1, 3));
    try F.near(.{ 0.5, 1.5 }, try F.at("\x14\x00\x00\x00" ++ half, 1, 3));
    try F.near(.{ 5.5, 11.5 }, try F.at("\x16\x00\x00\x00" ++ half ++ c, 1, 3));
    // a quarter turn counterclockwise
    try F.near(.{ -3, 1 }, try F.at("\x18\x00\x00\x00" ++ half, 1, 3));
    try F.near(.{ 27, 11 }, try F.at("\x1A\x00\x00\x00" ++ half ++ c, 1, 3));
    // the y axis leaning 45 degrees counterclockwise, to the left
    try F.near(.{ -2, 3 }, try F.at("\x1C\x00\x00\x00" ++ quarter ++ "\x00\x00", 1, 3));
    try F.near(.{ 1, 4 }, try F.at("\x1C\x00\x00\x00" ++ "\x00\x00" ++ quarter, 1, 3));
    try F.near(.{ 18, 3 }, try F.at("\x1E\x00\x00\x00" ++ quarter ++ "\x00\x00" ++ c, 1, 3));
    // xx 2, yx 0, xy 1, yy 3, dx 5, dy 7
    const m = "\x00\x02\x00\x00" ++ "\x00\x00\x00\x00" ++ "\x00\x01\x00\x00" ++ "\x00\x03\x00\x00" ++ "\x00\x05\x00\x00" ++ "\x00\x07\x00\x00";
    try F.near(.{ 10, 16 }, try F.at("\x0C\x00\x00\x00\x00\x00\x07" ++ m, 1, 3));
}

test "colr: a table cut short or of unknown paints is an error, not a crash" {
    try testing.expectError(error.EndOfStream, ColrTable.init("\x00\x01", true));
    try testing.expectError(error.PaintInvalid, paint.read(.{ .data = "\x63\x00\x00\x00" }, 0));
    try testing.expectError(error.EndOfStream, paint.read(.{ .data = "\x02\x00" }, 0));
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const sfnt = try Sfnt.init(testing.allocator, data, .{ .check = true });
    const whole = (sfnt.colr orelse return error.TestExpectedTable).r.data;
    for (14..whole.len) |n| {
        const colr = try ColrTable.init(whole[0..n], true);
        for (0..18) |g| {
            const root = colr.root(@fromBackingInt(@intCast(g))) catch continue orelse continue;
            switch (root) {
                .paint => |p| _ = colr.paintAt(p) catch {},
                .layers => _ = colr.layer(0) catch {},
            }
            _ = colr.clipBox(@fromBackingInt(@intCast(g))) catch {};
        }
    }
}
