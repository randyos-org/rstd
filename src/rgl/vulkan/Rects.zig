//! `VkSurface`'s rectangle instances on the GPU (N258): one pipeline
//! (`shaders/rect.zig`) and an instanced draw of four vertices per group,
//! clipped by a scissor, as `r_window_submit` draws a UI pass's groups
//! (`src/render/d3d11/render_d3d11.c`, commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools). `upload`
//! the frame's instances, then `draw` each group inside a render pass of
//! the canvas it was made for. Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vk = @import("vulkan");
const gpu = rstd.rgl.vulkan.gpu;
const Canvas = rstd.rgl.vulkan.gpu.Canvas;
const rglvk = rstd.rgl.vulkan;
const Texture = rstd.rgl.vulkan.gpu.Texture;
const shaders = rstd.rgl.shaders;
const sample = @import("../three/sample.zig");

const PixelBox = rstd.rgl.rect.PixelBox;
const RectInst = shaders.layout.RectInst;
const Rects = @This();

pipeline: gpu.Pipeline,
/// By `sample.Filter`; repeating, as the software path samples.
samplers: [2]vk.Sampler,
/// The texture of a group without one, never sampled.
white: Texture,
pool: vk.DescriptorPool,
white_set: vk.DescriptorSet,
instances: gpu.InstanceBuffer = .{},

fn attr(location: u32, comptime field: []const u8) vk.VertexInputAttributeDescription {
    return .{ .binding = 0, .location = location, .format = .r32g32b32a32_sfloat, .offset = @offsetOf(RectInst, field) };
}

fn color(location: u32, i: u32) vk.VertexInputAttributeDescription {
    return .{ .binding = 0, .location = location, .format = .r32g32b32a32_sfloat, .offset = @offsetOf(RectInst, "colors") + i * 16 };
}

pub const attrs = [_]vk.VertexInputAttributeDescription{
    attr(0, "dst"), attr(1, "src"), color(2, 0),      color(3, 1),
    color(4, 2),    color(5, 3),    attr(6, "radii"), attr(7, "style"),
};

/// The pipeline for `render_pass` (any of a canvas's), with its samplers
/// and the white texture.
pub fn create(ctx: Texture.Context, render_pass: vk.RenderPass) !Rects {
    const dev = ctx.dev;
    // straight alpha, blended in linear light by the sRGB target; alpha over alpha
    const pipeline = try gpu.createPipelineWith(dev, render_pass, shaders.rect_vert, shaders.rect_frag, &attrs, @sizeOf(RectInst), true, .{
        .blend = .straight,
        .push_size = @sizeOf(rglvk.RectGlobals),
    });
    errdefer pipeline.deinit(dev);
    const nearest = try Texture.sampler(dev, .nearest, .repeat);
    errdefer dev.destroySampler(nearest, null);
    const linear = try Texture.sampler(dev, .linear, .repeat);
    errdefer dev.destroySampler(linear, null);
    const white = try Texture.create(ctx, .r8g8b8a8_unorm, 1, 1, &.{ 255, 255, 255, 255 });
    errdefer white.deinit(dev);
    const pool = try Texture.descriptorPool(dev, 1);
    errdefer dev.destroyDescriptorPool(pool, null);
    const set = try white.descriptorSet(dev, pool, pipeline, nearest);
    return .{ .pipeline = pipeline, .samplers = .{ nearest, linear }, .white = white, .pool = pool, .white_set = set };
}

pub fn deinit(r: *Rects, dev: vk.DeviceProxy) void {
    r.instances.deinit(dev);
    dev.destroyDescriptorPool(r.pool, null);
    r.white.deinit(dev);
    for (r.samplers) |s| dev.destroySampler(s, null);
    r.pipeline.deinit(dev);
}

/// The sampler for `filter`.
pub fn sampler(r: *const Rects, filter: sample.Filter) vk.Sampler {
    return r.samplers[@backingInt(filter)];
}

/// Copies `surface`'s instances to the device, before the frame's commands
/// run; the last frame's must be done with the buffer.
pub fn upload(r: *Rects, dev: vk.DeviceProxy, mem_props: vk.PhysicalDeviceMemoryProperties, surface: *const rglvk.VkSurface) !void {
    try r.instances.upload(dev, mem_props, std.mem.sliceAsBytes(surface.rects.items));
}

/// Draws `op`'s instances, inside a render pass on a `width` by `height`
/// canvas, with `set` binding its texture (`white_set` for none) and
/// `texture_size` that texture's, within `limit`; nothing where its clip is
/// empty or its transform cannot be inverted, as on the software surface.
pub fn draw(r: *const Rects, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, op: rglvk.RectOp, set: vk.DescriptorSet, texture_size: [2]f32, width: u32, height: u32, limit: PixelBox) void {
    if (op.count == 0) return;
    const globals = rglvk.rectGlobals(op.group, width, height, texture_size) orelse return;
    const clip = rglvk.clipBox(op.group.clip, width, height) orelse return;
    const box = clip.intersect(limit) orelse return;
    dev.cmdSetScissor(cmd, 0, &.{Canvas.rect2D(box)});
    dev.cmdBindPipeline(cmd, .graphics, r.pipeline.handle);
    dev.cmdBindDescriptorSets(cmd, .graphics, r.pipeline.layout, 0, (&set)[0..1], null);
    dev.cmdPushConstants(cmd, r.pipeline.layout, .{ .vertex = true, .fragment = true }, 0, @sizeOf(rglvk.RectGlobals), &globals);
    const offsets = [_]vk.DeviceSize{0};
    dev.cmdBindVertexBuffers(cmd, 0, (&r.instances.buf)[0..1], &offsets);
    dev.cmdDraw(cmd, 4, op.count, 0, op.first);
}
