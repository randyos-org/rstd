//! A `VkSurface`'s ops on a `Canvas`, in draw order (N258): the canvas
//! cleared to the surface's clear color, then each group of rectangle
//! instances with its texture (N344), and each blur (N345); or, over the
//! last frame the canvas keeps, only a part of it (#506). `prepare`
//! outside the frame's command buffer (it uploads), `record` into it; the
//! canvas is left in `color_attachment_optimal`. `forget` the canvas
//! before destroying it. Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vk = @import("vulkan");
const Blur = rstd.rgl.vulkan.gpu.Blur;
const Canvas = rstd.rgl.vulkan.gpu.Canvas;
const Rects = rstd.rgl.vulkan.gpu.Rects;
const Texture = rstd.rgl.vulkan.gpu.Texture;
const Textures = rstd.rgl.vulkan.gpu.Textures;
const rglvk = rstd.rgl.vulkan;
const blur_mod = rstd.rgl.blur;
const PixelBox = rstd.rgl.rect.PixelBox;

const Allocator = std.mem.Allocator;
const Renderer = @This();

rects: Rects,
textures: Textures = .{},
blur: Blur,

/// What a frame draws on a canvas.
pub const Region = union(enum) {
    /// All of it, from the clear color.
    all,
    /// Only a part, over the last frame drawn on the canvas.
    part: Part,
};

/// A part of a frame (`rgl.drawlist.Damage.region`): all within `box`,
/// from the clear color; `again[i]` says whether the frame's blur `i` (of
/// those that blur any pixel) blurs again, all it reads being in `box`,
/// else its last result is put back.
pub const Part = struct {
    box: PixelBox,
    again: []const bool,
};

/// The pipelines for canvases of `canvas`'s format.
pub fn init(gpa: Allocator, ctx: Texture.Context, canvas: Canvas) !Renderer {
    _ = gpa;
    var rects = try Rects.create(ctx, canvas.load_pass);
    errdefer rects.deinit(ctx.dev);
    return .{ .rects = rects, .blur = try Blur.create(ctx.dev, canvas.load_pass) };
}

pub fn deinit(r: *Renderer, gpa: Allocator, dev: vk.DeviceProxy) void {
    r.blur.deinit(gpa, dev);
    r.textures.deinit(gpa, dev);
    r.rects.deinit(dev);
}

/// Drops what was made for the canvas last prepared, before it goes.
pub fn forget(r: *Renderer, dev: vk.DeviceProxy) void {
    r.blur.forget(dev);
}

/// Uploads what `surface`'s ops read on `canvas`; the last frame's
/// commands must be done. The region to record: `region`, or all of it
/// where a part cannot be drawn as asked (a blur not blurred again whose
/// result is not kept, a count of blurs that differs).
pub fn prepare(r: *Renderer, gpa: Allocator, ctx: Texture.Context, canvas: Canvas, surface: *const rglvk.VkSurface, region: Region) !Region {
    try r.rects.upload(ctx.dev, ctx.mem_props, surface);
    try r.textures.prepare(gpa, ctx, surface, r.rects.pipeline, r.rects.samplers);
    var count: usize = 0;
    var fits = true;
    for (surface.ops.items) |op| switch (op) {
        .rects => {},
        .blur => |o| if (blur_mod.pixelBox(canvas.width, canvas.height, o.area, o.clip, o.blur_size)) |area| {
            switch (region) {
                .all => {},
                .part => |p| fits = fits and count < p.again.len and (p.again[count] or r.blur.canPutBack(canvas, count, area.box)),
            }
            count += 1;
        },
    };
    if (count > 0) try r.blur.prepare(gpa, ctx, canvas, count);
    return switch (region) {
        .all => .all,
        .part => |p| if (fits and count == p.again.len) region else .all,
    };
}

/// Records `surface`'s ops onto `canvas` within `region`, as `prepare`
/// left them and returned it. `NotPrepared` when `prepare` did not see them.
pub fn record(r: *Renderer, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, canvas: Canvas, surface: *const rglvk.VkSurface, region: Region) error{NotPrepared}!void {
    const limit: PixelBox = switch (region) {
        .all => .{ .x0 = 0, .y0 = 0, .x1 = canvas.width, .y1 = canvas.height },
        .part => |p| p.box,
    };
    const clear = rglvk.clearValue(surface.clear_color);
    switch (region) {
        .all => canvas.begin(dev, cmd, clear),
        .part => {
            canvas.begin(dev, cmd, null);
            if (clear) |c| Canvas.clearBox(dev, cmd, limit, c);
        },
    }
    var bi: usize = 0;
    for (surface.ops.items) |op| switch (op) {
        .rects => |o| {
            var set = r.rects.white_set;
            var size: [2]f32 = .{ 1, 1 };
            if (o.group.texture) |img| {
                const t = r.textures.get(img, o.group.filter) orelse return error.NotPrepared;
                set = t.set;
                size = t.size;
            }
            r.rects.draw(dev, cmd, o, set, size, canvas.width, canvas.height, limit);
        },
        .blur => |o| if (blur_mod.pixelBox(canvas.width, canvas.height, o.area, o.clip, o.blur_size) != null) {
            const again = switch (region) {
                .all => true,
                .part => |p| p.again[bi],
            };
            if (again) {
                if (!r.blur.record(dev, cmd, canvas, o, bi)) return error.NotPrepared;
            } else r.blur.putBack(dev, cmd, bi, limit);
            bi += 1;
        },
    };
    dev.cmdEndRenderPass(cmd);
}
