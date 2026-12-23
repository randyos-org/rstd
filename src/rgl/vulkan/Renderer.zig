//! A `VkSurface`'s ops on a `Canvas`, in draw order (N258): the canvas
//! cleared to the surface's clear color, then each group of rectangle
//! instances with its texture (N344), and each blur (N345). `prepare`
//! outside the frame's command buffer (it uploads), `record` into it; the
//! canvas is left in `color_attachment_optimal`. `forget` the canvas
//! before destroying it. Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const vk = @import("vulkan");
const Blur = @import("Blur.zig");
const Canvas = @import("Canvas.zig");
const Rects = @import("Rects.zig");
const Texture = @import("Texture.zig");
const Textures = @import("Textures.zig");
const rglvk = @import("__root__.zig");

const Allocator = std.mem.Allocator;
const Renderer = @This();

rects: Rects,
textures: Textures = .{},
blur: Blur,

/// The pipelines for canvases of `canvas`'s format.
pub fn init(gpa: Allocator, ctx: Texture.Context, canvas: Canvas) !Renderer {
    _ = gpa;
    var rects = try Rects.create(ctx, canvas.load_pass);
    errdefer rects.deinit(ctx.dev);
    return .{ .rects = rects, .blur = try Blur.create(ctx.dev, canvas.load_pass) };
}

pub fn deinit(r: *Renderer, gpa: Allocator, dev: vk.DeviceProxy) void {
    r.blur.deinit(dev);
    r.textures.deinit(gpa, dev);
    r.rects.deinit(dev);
}

/// Drops what was made for the canvas last prepared, before it goes.
pub fn forget(r: *Renderer, dev: vk.DeviceProxy) void {
    r.blur.forget(dev);
}

/// Uploads what `surface`'s ops read on `canvas`; the last frame's
/// commands must be done.
pub fn prepare(r: *Renderer, gpa: Allocator, ctx: Texture.Context, canvas: Canvas, surface: *const rglvk.VkSurface) !void {
    try r.rects.upload(ctx.dev, ctx.mem_props, surface);
    try r.textures.prepare(gpa, ctx, surface, r.rects.pipeline, r.rects.samplers);
    for (surface.ops.items) |op| if (op == .blur) return r.blur.prepare(ctx, canvas);
}

/// Records `surface`'s ops onto `canvas`, as `prepare` left them.
/// `NotPrepared` when `prepare` did not see them.
pub fn record(r: *const Renderer, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, canvas: Canvas, surface: *const rglvk.VkSurface) error{NotPrepared}!void {
    canvas.begin(dev, cmd, rglvk.clearValue(surface.clear_color));
    for (surface.ops.items) |op| switch (op) {
        .rects => |o| {
            var set = r.rects.white_set;
            var size: [2]f32 = .{ 1, 1 };
            if (o.group.texture) |img| {
                const t = r.textures.get(img, o.group.filter) orelse return error.NotPrepared;
                set = t.set;
                size = t.size;
            }
            r.rects.draw(dev, cmd, o, set, size, canvas.width, canvas.height);
        },
        .blur => |o| if (!r.blur.record(dev, cmd, canvas, o)) return error.NotPrepared,
    };
    dev.cmdEndRenderPass(cmd);
}
