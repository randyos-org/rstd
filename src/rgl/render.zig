//! The backend-agnostic drawing API: gdi32-style primitives (line, box,
//! text) dispatched to the backend `surface` was created with. sw draws each
//! call at once; vulkan only records instances, and its append can fail
//! (allocation), hence `!void`.

const Surface = @import("Surface.zig");
const blur_mod = @import("blur.zig");
const geometry = @import("geometry.zig");
pub const Point = geometry.Point;
pub const PointF32 = geometry.PointF32;
pub const PointI32 = geometry.PointI32;
pub const Rect = geometry.Rect;
const color = @import("color/__root__.zig");
const RGBA = color.RGBA;
const RgbaImage = @import("image.zig").RgbaImage;
const rect_inst = @import("rect.zig");
const sw = @import("sw.zig");
const three = @import("three/__root__.zig");
const vulkan = @import("vulkan/__root__.zig");
pub const PipelineId = vulkan.PipelineId;
pub const custom_pipeline_id_start = vulkan.custom_pipeline_id_start;
const zigstd = @import("../zigstd.zig");

/// The backend module for `tag`; each has the same draw functions.
fn backend(comptime tag: Surface.Backend) type {
    return switch (tag) {
        .sw => sw,
        .vulkan => vulkan,
    };
}

/// Starts a new frame. `clear`, if given, replaces every pixel (sw) or
/// discards every batched instance (vulkan) left over from the last one.
pub fn beginFrame(surface: *Surface, clear: ?RGBA) void {
    switch (surface.impl) {
        inline else => |*s, tag| backend(tag).beginFrame(s, clear),
    }
}

/// Ends the current frame. For sw this is a no-op (every pixel is already
/// final); for vulkan it's still a no-op today (see vulkan/__root__.zig)
/// since nothing in rstd yet owns a device to submit the batch to.
pub fn endFrame(surface: *Surface) void {
    switch (surface.impl) {
        inline else => |*s, tag| backend(tag).endFrame(s),
    }
}

pub fn drawLine(surface: *Surface, p0: PointF32, p1: PointF32, width: f32, c: RGBA) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).drawLine(s, p0, p1, width, c),
    }
}

pub fn fillRect(surface: *Surface, rect: Rect, c: RGBA) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).fillRect(s, rect, c),
    }
}

pub fn strokeRect(surface: *Surface, rect: Rect, width: f32, c: RGBA) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).strokeRect(s, rect, width, c),
    }
}

pub fn fillRoundRect(surface: *Surface, rect: Rect, radius: f32, c: RGBA) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).fillRoundRect(s, rect, radius, c),
    }
}

pub fn fillCircle(surface: *Surface, center: PointF32, radius: f32, c: RGBA) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).fillCircle(s, center, radius, c),
    }
}

pub fn drawText(surface: *Surface, pos: Point, text: []const u8, c: RGBA) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).drawText(s, pos, text, c),
    }
}

pub fn drawImage(surface: *Surface, pos: Point, img: *const RgbaImage) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).drawImage(s, pos, img),
    }
}

/// Each three of `vertices` a triangle in clip space (`three.Vertex`):
/// depth, culling, near-plane clipping and textures as `options` says.
/// vulkan records them for `gpu.Triangles`.
pub fn drawTriangles(surface: *Surface, vertices: []const three.Vertex, options: three.Options) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).drawTriangles(s, vertices, options),
    }
}

/// Rectangle instances (`rect.zig`): rounded, bordered, soft-edged,
/// textured rectangles with a color at each corner, sharing `group`'s
/// texture, transform, clip and transparency. On vulkan they are recorded
/// for `gpu.Renderer` (N258); a textured group fails there with
/// `error.TexturesUnsupported` until N344.
pub fn drawRects(surface: *Surface, group: rect_inst.Group, instances: []const rect_inst.Instance) !void {
    switch (surface.impl) {
        inline else => |*s, tag| return backend(tag).drawRects(s, group, instances),
    }
}

/// A Gaussian blur of what is under `area` (`blur.zig`), within `clip`
/// and inside its corners of `corner_radii`; its scratch from `gpa`. sw
/// only so far: vulkan fails with `error.BlurUnsupported` (N258).
pub fn blur(gpa: zigstd.Allocator, surface: *Surface, area: rect_inst.Bounds, clip: ?rect_inst.Bounds, blur_size: f32, corner_radii: [4]f32) !void {
    switch (surface.impl) {
        .sw => |*s| try blur_mod.blurPixels(gpa, &s.target, area, clip, blur_size, corner_radii),
        .vulkan => return error.BlurUnsupported,
    }
}

/// Draws one instance of a caller-registered custom pipeline (a shader
/// other than rgl's own rect/glyph/image built-ins; e.g. an app's own
/// accelerated path for a common shape). vulkan-only: a custom shader has
/// no meaning to the sw backend, which has no shader/pipeline concept at
/// all to begin with, so this fails with `error.CustomShaderUnsupported`
/// there rather than silently doing nothing.
pub fn drawCustom(surface: *Surface, pipeline: PipelineId, comptime Instance: type, instance: Instance) !void {
    switch (surface.impl) {
        .sw => return error.CustomShaderUnsupported,
        .vulkan => |*v| try vulkan.drawCustom(v, pipeline, Instance, instance),
    }
}

test "the same call sequence runs on both backends" {
    const std = @import("std");
    const alloc = zigstd.testAllocator;

    const options_list = [_]Surface.InitOptions{
        .{ .sw = .{ .fill = color.RGBA.blank } },
        .{ .vulkan = .{} },
    };
    for (options_list) |options| {
        var surface = try Surface.init(alloc, 16, 16, options);
        defer surface.deinit(alloc);

        beginFrame(&surface, color.RGBA.blank);
        try fillRect(&surface, .{ .x = 0, .y = 0, .w = 4, .h = 4 }, .{ .r = 255, .g = 0, .b = 0, .a = 255 });
        try strokeRect(&surface, .{ .x = 4, .y = 4, .w = 4, .h = 4 }, 1, .{ .r = 0, .g = 255, .b = 0, .a = 255 });
        try fillRoundRect(&surface, .{ .x = 8, .y = 0, .w = 4, .h = 4 }, 1, .{ .r = 0, .g = 0, .b = 255, .a = 255 });
        try fillCircle(&surface, .{ .x = 12, .y = 12 }, 2, .{ .r = 255, .g = 255, .b = 0, .a = 255 });
        try drawLine(&surface, .{ .x = 0, .y = 15 }, .{ .x = 15, .y = 15 }, 1, .{ .r = 255, .g = 255, .b = 255, .a = 255 });
        try drawText(&surface, .{ .x = 0, .y = 8 }, "hi", .{ .r = 255, .g = 255, .b = 255, .a = 255 });

        var img = try RgbaImage.init(alloc, 2, 2, color.RGBA.blank);
        defer img.deinit(alloc);
        try drawImage(&surface, .{ .x = 0, .y = 0 }, &img);

        endFrame(&surface);
        std.mem.doNotOptimizeAway(&surface);
    }
}

test "drawRects draws on sw and is recorded on vulkan" {
    const alloc = zigstd.testAllocator;
    const white: color.RGBAf32 = .{ .r = 1, .g = 1, .b = 1, .a = 1 };
    const insts = [_]rect_inst.Instance{.{ .dst = .{ .max = .{ .x = 2, .y = 2 } }, .colors = @splat(white) }};

    var sw_surface = try Surface.init(alloc, 4, 4, .{ .sw = .{ .fill = color.RGBA.blank } });
    defer sw_surface.deinit(alloc);
    try drawRects(&sw_surface, .{}, &insts);
    try zigstd.testExpectTrue(sw_surface.impl.sw.target.getPixel(1, 1).equals(.{ .r = 255, .g = 255, .b = 255, .a = 255 }));
    try zigstd.testExpectTrue(sw_surface.impl.sw.target.getPixel(2, 2).equals(color.RGBA.blank));

    var vk_surface = try Surface.init(alloc, 4, 4, .{ .vulkan = .{} });
    defer vk_surface.deinit(alloc);
    try drawRects(&vk_surface, .{}, &insts);
    try zigstd.testExpectEqual(@as(usize, 1), vk_surface.impl.vulkan.ops.items.len);
}

test "drawCustom works on vulkan and is rejected cleanly on sw" {
    const alloc = zigstd.testAllocator;
    const MyInstance = extern struct { pos: [2]f32 };

    var vk_surface = try Surface.init(alloc, 4, 4, .{ .vulkan = .{} });
    defer vk_surface.deinit(alloc);
    try drawCustom(&vk_surface, custom_pipeline_id_start, MyInstance, .{ .pos = .{ 1, 2 } });

    var sw_surface = try Surface.init(alloc, 4, 4, .{ .sw = .{} });
    defer sw_surface.deinit(alloc);
    try zigstd.testExpectError(error.CustomShaderUnsupported, drawCustom(&sw_surface, custom_pipeline_id_start, MyInstance, .{ .pos = .{ 1, 2 } }));
}

test "drawTriangles draws on sw, depth buffer and all, and records on vulkan" {
    const alloc = zigstd.testAllocator;
    var sw_surface = try Surface.init(alloc, 8, 8, .{ .sw = .{ .fill = color.RGBA.blank, .depth = true } });
    defer sw_surface.deinit(alloc);
    beginFrame(&sw_surface, color.RGBA.blank);
    // counterclockwise as seen, covering the middle
    const tri = [_]three.Vertex{ .{ .pos = .{ -1, 1, 0.5, 1 } }, .{ .pos = .{ -1, -1, 0.5, 1 } }, .{ .pos = .{ 1, -1, 0.5, 1 } } };
    try drawTriangles(&sw_surface, &tri, .{});
    try zigstd.testExpectTrue(sw_surface.impl.sw.target.getPixel(1, 6).equals(.{ .r = 255, .g = 255, .b = 255, .a = 255 }));
    try zigstd.testExpectEqual(@as(f32, 0.5), sw_surface.impl.sw.depth.?[6 * 8 + 1]);

    var vk_surface = try Surface.init(alloc, 4, 4, .{ .vulkan = .{} });
    defer vk_surface.deinit(alloc);
    try drawTriangles(&vk_surface, &tri, .{});
    try zigstd.testExpectEqual(@as(usize, 3), vk_surface.impl.vulkan.vertices.items.len);
}
