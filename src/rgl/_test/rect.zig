//! Tests: rgl's rectangle instances: fill, corners, borders, soft edges,
//! per-corner colors, texture, shear, transform, clip and transparency.

const std = @import("std");
const rstd = @import("rstd");
const rect = rstd.rgl.rect;
const RgbaImage = @import("../image.zig").RgbaImage;
const color = rstd.rgl.color;

const testing = std.testing;
const RGBA = color.RGBA;
const RGBAf32 = color.RGBAf32;
const Instance = rect.Instance;

const size = 16;
const white: RGBAf32 = .{ .r = 1, .g = 1, .b = 1, .a = 1 };
const red: RGBAf32 = .{ .r = 1, .g = 0, .b = 0, .a = 1 };
const blue: RGBAf32 = .{ .r = 0, .g = 0, .b = 1, .a = 1 };
const black: RGBA = .{ .r = 0, .g = 0, .b = 0, .a = 255 };

fn canvas() !RgbaImage {
    return RgbaImage.init(testing.allocator, size, size, black);
}

/// A rectangle from (x0, y0) to (x1, y1) of one color.
fn box(x0: f32, y0: f32, x1: f32, y1: f32, c: RGBAf32) Instance {
    return .{ .dst = .{ .min = .{ .x = x0, .y = y0 }, .max = .{ .x = x1, .y = y1 } }, .colors = @splat(c) };
}

fn lit(img: RgbaImage, x: u32, y: u32) bool {
    return !img.getPixel(x, y).equals(black);
}

test "rect: a plain rectangle fills exactly its pixels" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    rect.drawPixels(&img, .{}, &.{box(4, 5, 10, 9, white)});
    for (0..size) |y| for (0..size) |x| {
        const inside = x >= 4 and x < 10 and y >= 5 and y < 9;
        try testing.expectEqual(inside, lit(img, @intCast(x), @intCast(y)));
    };
    try testing.expect(img.getPixel(4, 5).equals(.{ .r = 255, .g = 255, .b = 255, .a = 255 }));
}

test "rect: rounded corners leave the corner pixels out" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(0, 0, 16, 16, white);
    inst.corner_radii = @splat(6);
    rect.drawPixels(&img, .{}, &.{inst});
    for ([_][2]u32{ .{ 0, 0 }, .{ 15, 0 }, .{ 0, 15 }, .{ 15, 15 } }) |p| try testing.expect(!lit(img, p[0], p[1]));
    try testing.expect(lit(img, 8, 8));
    try testing.expect(lit(img, 8, 0));
    try testing.expect(lit(img, 0, 8));
}

test "rect: one rounded corner leaves the others square" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(0, 0, 16, 16, white);
    inst.corner_radii[@backingInt(rect.Corner.top_left)] = 8;
    rect.drawPixels(&img, .{}, &.{inst});
    try testing.expect(!lit(img, 0, 0));
    try testing.expect(lit(img, 15, 0));
    try testing.expect(lit(img, 15, 15));
}

test "rect: a border leaves the middle empty" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(2, 2, 14, 14, white);
    inst.border_thickness = 2;
    rect.drawPixels(&img, .{}, &.{inst});
    try testing.expect(lit(img, 2, 2));
    try testing.expect(lit(img, 3, 8));
    try testing.expect(lit(img, 13, 13));
    try testing.expect(!lit(img, 4, 4));
    try testing.expect(!lit(img, 8, 8));
    try testing.expect(!lit(img, 1, 8));
}

test "rect: soft edges fade from the middle outward" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(0, 0, 16, 16, white);
    inst.edge_softness = 2;
    rect.drawPixels(&img, .{}, &.{inst});
    const edge = img.getPixel(0, 8).r;
    const near = img.getPixel(2, 8).r;
    const middle = img.getPixel(8, 8).r;
    try testing.expect(edge < near);
    try testing.expect(near < middle);
    try testing.expectEqual(@as(u8, 255), middle);
}

test "rect: corner colors meet in between" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(0, 0, 16, 16, red);
    inst.colors[@backingInt(rect.Corner.top_right)] = blue;
    inst.colors[@backingInt(rect.Corner.bottom_right)] = blue;
    rect.drawPixels(&img, .{}, &.{inst});
    const left = img.getPixel(0, 8);
    const right = img.getPixel(15, 8);
    try testing.expect(left.r > 240 and left.b < 80);
    try testing.expect(right.b > 240 and right.r < 80);
    // both halfway in linear light, so well above half once encoded
    const mid = img.getPixel(8, 8);
    try testing.expect(mid.r > 170 and mid.r < 200);
    try testing.expect(mid.b > 170 and mid.b < 200);
}

test "rect: the texture's part is drawn, tinted" {
    var tex = try RgbaImage.init(testing.allocator, 4, 2, .{ .r = 255, .g = 255, .b = 255, .a = 255 });
    defer tex.deinit(testing.allocator);
    // its right half is transparent
    for (0..2) |y| for (2..4) |x| tex.setPixel(@intCast(x), @intCast(y), RGBA.blank);

    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(0, 0, 16, 8, red);
    inst.src = .{ .max = .{ .x = 4, .y = 2 } };
    var plain = box(0, 8, 16, 16, red);
    plain.omit_texture = true;
    rect.drawPixels(&img, .{ .texture = &tex }, &.{ inst, plain });
    try testing.expect(img.getPixel(2, 4).equals(.{ .r = 255, .g = 0, .b = 0, .a = 255 }));
    try testing.expect(!lit(img, 12, 4));
    try testing.expect(lit(img, 12, 12));
}

test "rect: shear moves the right edge down" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(0, 0, 16, 4, white);
    inst.shear = 8;
    rect.drawPixels(&img, .{}, &.{inst});
    try testing.expect(lit(img, 0, 1));
    try testing.expect(!lit(img, 15, 1));
    try testing.expect(lit(img, 15, 9));
    try testing.expect(!lit(img, 0, 9));
}

test "rect: the transform scales and moves, the clip cuts" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    const xform: rect.Transform = .{ .{ 2, 0, 4 }, .{ 0, 2, 2 }, .{ 0, 0, 1 } };
    rect.drawPixels(&img, .{ .xform = xform }, &.{box(0, 0, 3, 3, white)});
    for (0..size) |y| for (0..size) |x| {
        const inside = x >= 4 and x < 10 and y >= 2 and y < 8;
        try testing.expectEqual(inside, lit(img, @intCast(x), @intCast(y)));
    };

    var cut = try canvas();
    defer cut.deinit(testing.allocator);
    const clip: rect.Bounds = .{ .min = .{ .x = 6, .y = 0 }, .max = .{ .x = 16, .y = 4 } };
    rect.drawPixels(&cut, .{ .xform = xform, .clip = clip }, &.{box(0, 0, 3, 3, white)});
    try testing.expect(!lit(cut, 5, 3));
    try testing.expect(lit(cut, 6, 3));
    try testing.expect(!lit(cut, 6, 4));
}

test "rect: transparency fades a group, and nothing is drawn at 1" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    rect.drawPixels(&img, .{ .transparency = 0.5 }, &.{box(0, 0, 8, 16, white)});
    rect.drawPixels(&img, .{ .transparency = 1 }, &.{box(8, 0, 16, 16, white)});
    const half = img.getPixel(4, 8).r;
    // half of white in linear light is about 188 encoded
    try testing.expect(half > 180 and half < 195);
    try testing.expect(!lit(img, 12, 8));
}

test "rect: off the target, empty and degenerate rectangles draw nothing and do not trap" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    const nan = std.math.nan(f32);
    rect.drawPixels(&img, .{}, &.{
        box(-40, -40, -8, -8, white),
        box(20, 20, 400, 400, white),
        box(4, 4, 4, 9, white),
        box(nan, 0, 8, 8, white),
    });
    rect.drawPixels(&img, .{ .xform = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 1 } } }, &.{box(0, 0, 8, 8, white)});
    for (0..size) |y| for (0..size) |x| try testing.expect(!lit(img, @intCast(x), @intCast(y)));

    // partly on the target
    rect.drawPixels(&img, .{}, &.{box(-8, -8, 2, 2, white)});
    try testing.expect(lit(img, 1, 1));
    try testing.expect(!lit(img, 2, 2));
}

test "rect: bounds contain, intersect, center, shift and transform" {
    const b = rect.Bounds.fromPosSize(.{ .x = 2, .y = 4 }, .{ .x = 6, .y = 4 });
    try testing.expect(b.contains(.{ .x = 2, .y = 4 }) and !b.contains(.{ .x = 8, .y = 6 }));
    const o = b.intersect(.{ .min = .{ .x = 5, .y = 0 }, .max = .{ .x = 20, .y = 6 } });
    try testing.expectEqual(rect.Bounds{ .min = .{ .x = 5, .y = 4 }, .max = .{ .x = 8, .y = 6 } }, o);
    try testing.expectEqual(@as(f32, 5), b.center().x);
    try testing.expectEqual(@as(f32, 9), b.shift(.{ .x = 1, .y = 1 }).max.y);
    const t = b.transform(.{ .{ 2, 0, 1 }, .{ 0, 1, -1 }, .{ 0, 0, 1 } });
    try testing.expectEqual(rect.Bounds{ .min = .{ .x = 5, .y = 3 }, .max = .{ .x = 17, .y = 7 } }, t);
    try testing.expectEqual(white, RGBAf32.fromArray(white.toArray()));
}

test "rect: bounds unite and pad" {
    const b = rect.Bounds.fromPosSize(.{ .x = 2, .y = 4 }, .{ .x = 6, .y = 4 });
    const u = b.unite(.{ .min = .{ .x = 5, .y = 0 }, .max = .{ .x = 20, .y = 6 } });
    try testing.expectEqual(rect.Bounds{ .min = .{ .x = 2, .y = 0 }, .max = .{ .x = 20, .y = 8 } }, u);
    try testing.expectEqual(rect.Bounds{ .min = .{ .x = 1, .y = 3 }, .max = .{ .x = 9, .y = 9 } }, b.pad(1));
    try testing.expectEqual(rect.Bounds{ .min = .{ .x = 3, .y = 5 }, .max = .{ .x = 7, .y = 7 } }, b.pad(-1));
}

test "rect: a square's middle, drawn without the shader when only moved, matches the shader's" {
    // turned a quarter about its center, every pixel goes through the shader
    const turned: rect.Transform = .{ .{ 0, -1, 16 }, .{ 1, 0, 0 }, .{ 0, 0, 1 } };
    var glass = box(2, 2, 14, 14, .{ .r = 0.3, .g = 0.6, .b = 0.9, .a = 0.6 });
    glass.corner_radii = @splat(2);
    glass.edge_softness = 1;
    var frame = box(1, 1, 15, 15, red);
    frame.border_thickness = 2;
    frame.corner_radii = @splat(3);
    for ([_]Instance{ glass, frame }) |inst| {
        var moved = try canvas();
        defer moved.deinit(testing.allocator);
        var shaded = try canvas();
        defer shaded.deinit(testing.allocator);
        rect.drawPixels(&moved, .{}, &.{inst});
        rect.drawPixels(&shaded, .{ .xform = turned }, &.{inst});
        for (0..size) |y| for (0..size) |x| {
            const a = moved.getPixel(@intCast(x), @intCast(y));
            const b = shaded.getPixel(@intCast(x), @intCast(y));
            inline for (.{ "r", "g", "b", "a" }) |ch| {
                try testing.expect(@abs(@as(i16, @field(a, ch)) - @as(i16, @field(b, ch))) <= 1);
            }
        };
        // the middle was drawn, or left alone for the border
        try testing.expectEqual(inst.border_thickness == 0, lit(moved, 8, 8));
    }
}

test "rect: a translucent middle over pixels that differ and repeat matches a pixel at a time" {
    var whole = try canvas();
    defer whole.deinit(testing.allocator);
    var pixels = try canvas();
    defer pixels.deinit(testing.allocator);
    // runs of like pixels under it, and lone ones
    for (0..size) |x| {
        const shade: u8 = if (x % 5 < 3) 40 else @intCast(x * 13);
        for (0..size) |y| for ([_]*RgbaImage{ &whole, &pixels }) |img| img.setPixel(@intCast(x), @intCast(y), .{ .r = shade, .g = 200, .b = shade / 2, .a = 255 });
    }
    const glass: RGBAf32 = .{ .r = 0.3, .g = 0.6, .b = 0.9, .a = 0.6 };
    rect.drawPixels(&whole, .{}, &.{box(0, 0, 16, 16, glass)});
    for (0..size) |y| for (0..size) |x| {
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        rect.drawPixels(&pixels, .{}, &.{box(fx, fy, fx + 1, fy + 1, glass)});
    };
    try testing.expectEqualSlices(RGBA, pixels.data, whole.data);
}

test "rect: an instance with only transparent colors leaves every pixel alone" {
    var img = try canvas();
    defer img.deinit(testing.allocator);
    var inst = box(0, 0, 16, 16, .{ .r = 1, .g = 1, .b = 1, .a = 0 });
    inst.edge_softness = 8;
    inst.corner_radii = @splat(4);
    rect.drawPixels(&img, .{}, &.{inst});
    rect.drawPixels(&img, .{ .transparency = 1 }, &.{box(0, 0, 16, 16, white)});
    for (img.data) |p| try testing.expect(p.equals(black));
}

test "rect: a glyph's texels drawn without the shader match the shader's" {
    // a 5 by 4 texture of coverage, some texels empty, some partial
    var texture = try RgbaImage.init(testing.allocator, 5, 4, .{ .r = 255, .g = 255, .b = 255, .a = 0 });
    defer texture.deinit(testing.allocator);
    for (0..4) |y| for (0..5) |x| {
        const a: u8 = @intCast((x * 61 + y * 97) % 256);
        texture.setPixel(@intCast(x), @intCast(y), .{ .r = 255, .g = @intCast(x * 40), .b = 200, .a = if (a < 60) 0 else a });
    };
    var glyph: Instance = .{ .dst = .{ .min = .{ .x = 3.3, .y = 2.6 }, .max = .{ .x = 12.1, .y = 13.9 } }, .src = .{ .min = .{ .x = 0.4, .y = 0.2 }, .max = .{ .x = 4.7, .y = 3.9 } }, .colors = @splat(.{ .r = 0.9, .g = 0.7, .b = 0.3, .a = 0.8 }) };
    glyph.edge_softness = 0.5;
    // moved only, it takes the shortcut; with a shear too small to move a
    // pixel's center, the shader
    const moved: rect.Transform = .{ .{ 1, 0, 0.25 }, .{ 0, 1, 0.5 }, .{ 0, 0, 1 } };
    const sheared: rect.Transform = .{ .{ 1, 1e-30, 0.25 }, .{ 0, 1, 0.5 }, .{ 0, 0, 1 } };
    var fast = try canvas();
    defer fast.deinit(testing.allocator);
    var shaded = try canvas();
    defer shaded.deinit(testing.allocator);
    for ([_]*RgbaImage{ &fast, &shaded }) |img| for (img.data, 0..) |*p, i| {
        p.* = .{ .r = @intCast(i % 256), .g = @intCast(i * 7 % 256), .b = 90, .a = 255 };
    };
    rect.drawPixels(&fast, .{ .texture = &texture, .xform = moved, .transparency = 0.2 }, &.{glyph});
    rect.drawPixels(&shaded, .{ .texture = &texture, .xform = sheared, .transparency = 0.2 }, &.{glyph});
    try testing.expectEqualSlices(RGBA, shaded.data, fast.data);
    // and something was drawn
    var changed = false;
    for (fast.data, 0..) |p, i| changed = changed or !p.equals(.{ .r = @intCast(i % 256), .g = @intCast(i * 7 % 256), .b = 90, .a = 255 });
    try testing.expect(changed);
}
