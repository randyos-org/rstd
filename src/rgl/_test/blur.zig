//! Tests: the software blur's kernel, area, clip and corners.

const std = @import("std");
const blur = @import("../blur.zig");
const color = @import("../color/__root__.zig");
const rect = @import("../rect.zig");
const RgbaImage = @import("../image.zig").RgbaImage;

const testing = std.testing;
const RGBA = color.RGBA;

const black: RGBA = .{ .r = 0, .g = 0, .b = 0, .a = 255 };
const white: RGBA = .{ .r = 255, .g = 255, .b = 255, .a = 255 };

fn box(x0: f32, y0: f32, x1: f32, y1: f32) rect.Bounds {
    return .{ .min = .{ .x = x0, .y = y0 }, .max = .{ .x = x1, .y = y1 } };
}

/// A 32 by 32 image, black with a white column at x 16.
fn stripe() !RgbaImage {
    var img = try RgbaImage.init(testing.allocator, 32, 32, black);
    for (0..32) |y| img.setPixel(16, @intCast(y), white);
    return img;
}

test "blur: the kernel of a size, as the reference's" {
    var w: [blur.max_taps]f32 = undefined;
    // too small to blur
    try testing.expectEqual(@as(usize, 1), blur.weights(1, &w));
    try testing.expectEqual(@as(f32, 1), w[0]);
    try testing.expectEqual(@as(usize, 1), blur.weights(1.5, &w));
    // size 10: a standard deviation of 4.5, ten taps from the center
    try testing.expectEqual(@as(usize, 10), blur.weights(10, &w));
    const stdev: f32 = 4.5;
    const scale = 1 / @sqrt(2 * std.math.pi * stdev * stdev);
    try testing.expectApproxEqAbs(scale, w[0], 1e-6);
    try testing.expectApproxEqAbs(scale * @exp(-81 / (2 * stdev * stdev)), w[9], 1e-6);
    try testing.expectEqual(@as(f32, 0), w[10]);
    // the size is held to the kernel's
    try testing.expectEqual(@as(usize, blur.max_taps), blur.weights(500, &w));
}

test "blur: spreads light within the area alone" {
    var img = try stripe();
    defer img.deinit(testing.allocator);
    try blur.blurPixels(testing.allocator, &img, box(4, 4, 28, 28), null, 6, @splat(0));
    // the column is spread to its neighbors, symmetrically, and dimmed
    const mid = img.getPixel(16, 16);
    const left = img.getPixel(15, 16);
    const right = img.getPixel(17, 16);
    try testing.expect(mid.r < 255 and mid.r > left.r);
    try testing.expectEqual(left.r, right.r);
    try testing.expect(left.r > 0);
    try testing.expectEqual(mid.r, mid.g);
    // far enough off, nothing reaches
    try testing.expect(img.getPixel(8, 16).equals(black));
    // outside the area, and in the two pixels inside its edge, untouched
    try testing.expect(img.getPixel(16, 2).equals(white));
    try testing.expect(img.getPixel(16, 5).equals(white));
    try testing.expect(img.getPixel(15, 2).equals(black));
    // the rows above and below are blurred too before the vertical pass:
    // a uniform column stays uniform down to the area's edge
    try testing.expect(img.getPixel(16, 6).equals(img.getPixel(16, 16)));
}

test "blur: within the clip, and inside the corners" {
    var img = try stripe();
    defer img.deinit(testing.allocator);
    try blur.blurPixels(testing.allocator, &img, box(4, 4, 28, 28), box(0, 0, 32, 12), 6, @splat(0));
    try testing.expect(!img.getPixel(16, 10).equals(white));
    try testing.expect(img.getPixel(16, 12).equals(white));
    try testing.expect(img.getPixel(15, 12).equals(black));

    // a round corner leaves its outside alone
    var corner = try RgbaImage.init(testing.allocator, 32, 32, white);
    defer corner.deinit(testing.allocator);
    corner.setPixel(7, 7, black);
    corner.setPixel(16, 16, black);
    try blur.blurPixels(testing.allocator, &corner, box(4, 4, 28, 28), null, 6, @splat(8));
    try testing.expect(corner.getPixel(7, 7).equals(black));
    try testing.expect(!corner.getPixel(16, 16).equals(black));
}

test "blur: nothing for an empty area or a size of one" {
    var img = try stripe();
    defer img.deinit(testing.allocator);
    try blur.blurPixels(testing.allocator, &img, box(20, 20, 20, 30), null, 6, @splat(0));
    try blur.blurPixels(testing.allocator, &img, box(0, 0, 32, 32), null, 1, @splat(0));
    try blur.blurPixels(testing.allocator, &img, box(4, 4, 28, 28), box(10, 10, 5, 5), 6, @splat(0));
    try blur.blurPixels(testing.allocator, &img, box(-40, -40, -10, -10), null, 6, @splat(0));
    for (0..32) |y| for (0..32) |x| {
        try testing.expect(img.getPixel(@intCast(x), @intCast(y)).equals(if (x == 16) white else black));
    };
}
