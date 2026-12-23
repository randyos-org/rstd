//! `drawRects` on a `VkSurface` and its helpers, without a device (N258).

const rglvk = @import("../__root__.zig");
const rect = @import("../../rect.zig");
const RgbaImage = @import("../../image.zig").RgbaImage;
const zigstd = @import("../../../zigstd.zig");

const white: [4]@import("../../color/__root__.zig").RGBAf32 = @splat(.{ .r = 1, .g = 1, .b = 1, .a = 1 });

test "drawRects records instances and merges consecutive runs of one group" {
    const alloc = zigstd.testAllocator;
    var surface = try rglvk.VkSurface.init(alloc, 10, 10, .{});
    defer surface.deinit(alloc);
    const insts = [_]rect.Instance{
        .{ .dst = .{ .min = .{ .x = 1, .y = 2 }, .max = .{ .x = 3, .y = 4 } }, .colors = white, .corner_radii = .{ 1, 2, 3, 4 }, .border_thickness = 5, .edge_softness = 6, .omit_texture = true, .shear = 7 },
        .{ .dst = .{ .min = .{ .x = 0, .y = 0 }, .max = .{ .x = 1, .y = 1 } }, .colors = white },
    };
    try rglvk.drawRects(&surface, .{}, &insts);
    try rglvk.drawRects(&surface, .{}, insts[1..]);
    try rglvk.drawRects(&surface, .{ .transparency = 0.5 }, insts[0..1]);
    try rglvk.drawRects(&surface, .{}, &.{});
    try zigstd.testExpectEqual(@as(usize, 4), surface.rects.items.len);
    const got = surface.rects.items[0];
    try zigstd.testExpectEqual([4]f32{ 1, 2, 3, 4 }, got.dst);
    try zigstd.testExpectEqual([4]f32{ 1, 2, 3, 4 }, got.radii);
    try zigstd.testExpectEqual([4]f32{ 5, 6, 1, 7 }, got.style);
    try zigstd.testExpectEqual([4]f32{ 1, 1, 1, 1 }, got.colors[3]);
    try zigstd.testExpectEqual(@as(usize, 2), surface.ops.items.len);
    try zigstd.testExpectEqual(@as(u32, 3), surface.ops.items[0].rects.count);
    try zigstd.testExpectEqual(@as(u32, 3), surface.ops.items[1].rects.first);

    rglvk.clearBatches(&surface);
    try zigstd.testExpectEqual(@as(usize, 0), surface.rects.items.len);
    try zigstd.testExpectEqual(@as(usize, 0), surface.ops.items.len);
}

test "drawRects: groups of other textures are ops of their own" {
    const alloc = zigstd.testAllocator;
    var surface = try rglvk.VkSurface.init(alloc, 10, 10, .{});
    defer surface.deinit(alloc);
    var a = try RgbaImage.init(alloc, 1, 1, .blank);
    defer a.deinit(alloc);
    var b = try RgbaImage.init(alloc, 1, 1, .blank);
    defer b.deinit(alloc);
    const inst = [_]rect.Instance{.{ .dst = .{ .max = .{ .x = 1, .y = 1 } }, .colors = white }};
    try rglvk.drawRects(&surface, .{ .texture = &a }, &inst);
    try rglvk.drawRects(&surface, .{ .texture = &a }, &inst);
    try rglvk.drawRects(&surface, .{ .texture = &b }, &inst);
    try rglvk.drawRects(&surface, .{ .texture = &b, .filter = .bilinear }, &inst);
    try zigstd.testExpectEqual(@as(usize, 3), surface.ops.items.len);
    try zigstd.testExpectEqual(@as(u32, 2), surface.ops.items[0].rects.count);
    try zigstd.testExpectEqual(@as(u32, 1), rglvk.rectGlobals(surface.ops.items[1].rects.group, 10, 10, .{ 1, 1 }).?.textured);
}

test "rectGlobals: the transform's rows and scale, nothing for one that cannot be inverted" {
    const g = rglvk.rectGlobals(.{ .xform = .{ .{ 0, -2, 5 }, .{ 3, 0, 6 }, .{ 0, 0, 1 } }, .transparency = 0.25 }, 64, 32, .{ 8, 4 }).?;
    try zigstd.testExpectEqual([2]f32{ 64, 32 }, g.viewport);
    try zigstd.testExpectEqual([4]f32{ 0, -2, 5, 0 }, g.xform_x);
    try zigstd.testExpectEqual([4]f32{ 3, 0, 6, 0 }, g.xform_y);
    try zigstd.testExpectEqual([2]f32{ 3, 2 }, g.scale);
    try zigstd.testExpectEqual(@as(f32, 0.75), g.opacity);
    try zigstd.testExpectEqual(@as(u32, 0), g.textured);
    try zigstd.testExpectTrue(rglvk.rectGlobals(.{ .xform = .{ .{ 1, 2, 0 }, .{ 2, 4, 0 }, .{ 0, 0, 1 } } }, 4, 4, .{ 1, 1 }) == null);
}

test "clipBox: whole pixels as rect.pixelBox cuts them, nothing for an empty clip" {
    const full = rglvk.clipBox(null, 20, 10).?;
    try zigstd.testExpectEqual(rect.PixelBox{ .x0 = 0, .y0 = 0, .x1 = 20, .y1 = 10 }, full);
    const cut = rglvk.clipBox(.{ .min = .{ .x = 2.7, .y = -3 }, .max = .{ .x = 9.9, .y = 40 } }, 20, 10).?;
    try zigstd.testExpectEqual(rect.PixelBox{ .x0 = 2, .y0 = 0, .x1 = 9, .y1 = 10 }, cut);
    try zigstd.testExpectTrue(rglvk.clipBox(.{ .min = .{ .x = 5, .y = 5 }, .max = .{ .x = 5.5, .y = 9 } }, 20, 10) == null);
    try zigstd.testExpectTrue(rglvk.clipBox(.{ .min = .{ .x = 30, .y = 0 }, .max = .{ .x = 40, .y = 9 } }, 20, 10) == null);
    try zigstd.testExpectTrue(rglvk.clipBox(null, 0, 10) == null);
}

test "clearValue: the clear color in linear light, none kept as none" {
    try zigstd.testExpectTrue(rglvk.clearValue(null) == null);
    const v = rglvk.clearValue(.{ .r = 255, .g = 0, .b = 188, .a = 51 }).?;
    try zigstd.testExpectEqual(@as(f32, 1), v[0]);
    try zigstd.testExpectEqual(@as(f32, 0), v[1]);
    try zigstd.testExpectApproxEqAbs(@as(f32, 0.5), v[2], 0.01);
    try zigstd.testExpectApproxEqAbs(@as(f32, 0.2), v[3], 0.001);
}

test "blur: recorded in order, and a group after it is an op of its own" {
    const alloc = zigstd.testAllocator;
    var surface = try rglvk.VkSurface.init(alloc, 10, 10, .{});
    defer surface.deinit(alloc);
    const inst = [_]rect.Instance{.{ .dst = .{ .max = .{ .x = 1, .y = 1 } }, .colors = white }};
    try rglvk.drawRects(&surface, .{}, &inst);
    try rglvk.blur(&surface, .{ .max = .{ .x = 8, .y = 8 } }, null, 6, .{ 1, 2, 3, 4 });
    try rglvk.drawRects(&surface, .{}, &inst);
    try zigstd.testExpectEqual(@as(usize, 3), surface.ops.items.len);
    try zigstd.testExpectEqual([4]f32{ 1, 2, 3, 4 }, surface.ops.items[1].blur.corner_radii);
    try zigstd.testExpectEqual(@as(u32, 1), surface.ops.items[2].rects.first);
}
