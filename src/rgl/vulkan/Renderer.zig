//! A `VkSurface`'s ops on a `Canvas`, in draw order (N258): the canvas
//! cleared to the surface's clear color, then each group of rectangle
//! instances with its texture (N344). `prepare` outside the frame's
//! command buffer (it uploads), `record` into it; the canvas is left in
//! `color_attachment_optimal`. Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const vk = @import("vulkan");
const Canvas = @import("Canvas.zig");
const Rects = @import("Rects.zig");
const Texture = @import("Texture.zig");
const Textures = @import("Textures.zig");
const rglvk = @import("__root__.zig");

const Allocator = std.mem.Allocator;
const Renderer = @This();

rects: Rects,
textures: Textures = .{},

/// The pipelines for canvases of `canvas`'s format.
pub fn init(gpa: Allocator, ctx: Texture.Context, canvas: Canvas) !Renderer {
    _ = gpa;
    return .{ .rects = try Rects.create(ctx, canvas.load_pass) };
}

pub fn deinit(r: *Renderer, gpa: Allocator, dev: vk.DeviceProxy) void {
    r.textures.deinit(gpa, dev);
    r.rects.deinit(dev);
}

/// Uploads what `surface`'s ops read; the last frame's commands must be done.
pub fn prepare(r: *Renderer, gpa: Allocator, ctx: Texture.Context, surface: *const rglvk.VkSurface) !void {
    try r.rects.upload(ctx.dev, ctx.mem_props, surface);
    try r.textures.prepare(gpa, ctx, surface, r.rects.pipeline, r.rects.samplers);
}

/// Records `surface`'s ops onto `canvas`, as `prepare` left them.
pub fn record(r: *const Renderer, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, canvas: Canvas, surface: *const rglvk.VkSurface) !void {
    canvas.begin(dev, cmd, rglvk.clearValue(surface.clear_color));
    for (surface.ops.items) |op| switch (op) {
        .rects => |o| {
            var set = r.rects.white_set;
            var size: [2]f32 = .{ 1, 1 };
            if (o.group.texture) |img| {
                const t = r.textures.get(img, o.group.filter) orelse return error.TextureNotPrepared;
                set = t.set;
                size = t.size;
            }
            r.rects.draw(dev, cmd, o, set, size, canvas.width, canvas.height);
        },
    };
    dev.cmdEndRenderPass(cmd);
}
