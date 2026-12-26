//! `VkSurface`'s blurs on the device (N345), as `rgl.blur` blurs on the
//! software surface: across, the canvas read into a float scratch image;
//! down, the scratch read into an image of the blur's own, which is then
//! drawn on the canvas inside the area's mask (`shaders/blur.zig`). All
//! read a texel at a time through a nearest sampler that clamps to the
//! edges. That image keeps the result: a frame that draws only part of the
//! canvas and leaves what the blur reads as it was (#506) draws it again,
//! as `Damage` puts it back on the software surface; drawn and not copied,
//! as a copy costs a device far more than its pixels (N500). `prepare`
//! once the canvas is known, `record` or `putBack` in a render pass of it.
//! Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const vk = @import("vulkan");
const gpu = @import("gpu.zig");
const Canvas = @import("Canvas.zig");
const Texture = @import("Texture.zig");
const rglvk = @import("__root__.zig");
const blur = @import("../blur.zig");
const rect = @import("../rect.zig");
const shaders = @import("../shaders/__root__.zig");

const Allocator = std.mem.Allocator;
const PixelBox = rect.PixelBox;
const Blur = @This();

/// Linear light at full precision, as the software path sums it.
pub const scratch_format: vk.Format = .r32g32b32a32_sfloat;

/// Into the scratch, as is.
across: gpu.Pipeline,
/// Into a blur's own image, as is.
down: gpu.Pipeline,
/// Onto the canvas, straight alpha: 0 outside the mask keeps the canvas.
onto: gpu.Pipeline,
/// The scratch's render passes' kind, for `across`.
scratch_pass: vk.RenderPass,
sampler: vk.Sampler,
/// What follows is made for one canvas, the one of `for_view`; `forget`
/// it before that canvas goes.
for_view: vk.ImageView = .null,
scratch: ?Canvas = null,
pool: vk.DescriptorPool = .null,
/// Reading the canvas, and reading the scratch.
canvas_set: vk.DescriptorSet = .null,
scratch_set: vk.DescriptorSet = .null,
/// By blur of a frame, in order: its last result, where `box` says.
kept: std.ArrayList(Kept) = .empty,

/// A blur's last result, in an image of the canvas's size and format.
const Kept = struct {
    canvas: Canvas,
    pool: vk.DescriptorPool,
    /// Reading `canvas`.
    set: vk.DescriptorSet,
    /// Where it holds the result; null before the first.
    box: ?PixelBox = null,
    /// What draws it on the canvas.
    globals: rglvk.BlurGlobals = undefined,

    fn init(ctx: Texture.Context, onto: gpu.Pipeline, sampler: vk.Sampler, like: Canvas) !Kept {
        const canvas = try Canvas.init(ctx.dev, ctx.mem_props, like.format, like.width, like.height);
        errdefer canvas.deinit(ctx.dev);
        const pool = try Texture.descriptorPool(ctx.dev, 1);
        errdefer ctx.dev.destroyDescriptorPool(pool, null);
        return .{ .canvas = canvas, .pool = pool, .set = try Texture.viewSet(ctx.dev, pool, onto, canvas.view, sampler) };
    }

    fn deinit(k: Kept, dev: vk.DeviceProxy) void {
        dev.destroyDescriptorPool(k.pool, null);
        k.canvas.deinit(dev);
    }
};

pub fn create(dev: vk.DeviceProxy, canvas_pass: vk.RenderPass) !Blur {
    const scratch_pass = try Canvas.renderPass(dev, scratch_format, .clear, .undefined);
    errdefer dev.destroyRenderPass(scratch_pass, null);
    const options: gpu.PipelineOptions = .{ .blend = .none, .push_size = @sizeOf(rglvk.BlurGlobals) };
    const across = try gpu.createPipelineWith(dev, scratch_pass, shaders.blur_vert, shaders.blur_frag, &.{}, 0, true, options);
    errdefer across.deinit(dev);
    const down = try gpu.createPipelineWith(dev, canvas_pass, shaders.blur_vert, shaders.blur_frag, &.{}, 0, true, options);
    errdefer down.deinit(dev);
    var onto_options = options;
    onto_options.blend = .straight;
    const onto = try gpu.createPipelineWith(dev, canvas_pass, shaders.blur_vert, shaders.blur_frag, &.{}, 0, true, onto_options);
    errdefer onto.deinit(dev);
    const sampler = try Texture.sampler(dev, .nearest, .clamp_to_edge);
    return .{ .across = across, .down = down, .onto = onto, .scratch_pass = scratch_pass, .sampler = sampler };
}

pub fn deinit(b: *Blur, gpa: Allocator, dev: vk.DeviceProxy) void {
    b.forget(dev);
    b.kept.deinit(gpa);
    dev.destroySampler(b.sampler, null);
    b.onto.deinit(dev);
    b.down.deinit(dev);
    b.across.deinit(dev);
    dev.destroyRenderPass(b.scratch_pass, null);
}

/// Drops what was made for the last canvas, before it is destroyed.
pub fn forget(b: *Blur, dev: vk.DeviceProxy) void {
    if (b.pool != .null) dev.destroyDescriptorPool(b.pool, null);
    if (b.scratch) |s| s.deinit(dev);
    for (b.kept.items) |k| k.deinit(dev);
    b.kept.clearRetainingCapacity();
    b.pool = .null;
    b.scratch = null;
    b.for_view = .null;
}

/// The scratch image, the sets and an image for each of `count` blurs'
/// results, for `canvas`; made again for a new one.
pub fn prepare(b: *Blur, gpa: Allocator, ctx: Texture.Context, canvas: Canvas, count: usize) !void {
    const dev = ctx.dev;
    if (b.for_view != canvas.view) {
        b.forget(dev);
        const scratch = try Canvas.init(dev, ctx.mem_props, scratch_format, canvas.width, canvas.height);
        errdefer scratch.deinit(dev);
        const pool = try Texture.descriptorPool(dev, 2);
        errdefer dev.destroyDescriptorPool(pool, null);
        b.canvas_set = try Texture.viewSet(dev, pool, b.across, canvas.view, b.sampler);
        b.scratch_set = try Texture.viewSet(dev, pool, b.down, scratch.view, b.sampler);
        b.scratch = scratch;
        b.pool = pool;
        b.for_view = canvas.view;
    }
    try b.kept.ensureTotalCapacity(gpa, count);
    while (b.kept.items.len < count) b.kept.appendAssumeCapacity(try .init(ctx, b.onto, b.sampler, canvas));
}

/// Whether blur `i` of a frame on `canvas` can be put back: its result is
/// kept there for `area`.
pub fn canPutBack(b: *const Blur, canvas: Canvas, i: usize, area: PixelBox) bool {
    if (b.for_view != canvas.view or i >= b.kept.items.len) return false;
    const box = b.kept.items[i].box orelse return false;
    return std.meta.eql(box, area);
}

/// Records `op`, blur `i` of the frame, on `canvas`, which is in a render
/// pass begun by `begin`, and keeps its result: that pass is ended and the
/// canvas left in one that draws over it. False, recording nothing, when
/// `prepare` was not given this canvas or that many blurs.
pub fn record(b: *Blur, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, canvas: Canvas, op: rglvk.BlurOp, i: usize) bool {
    const area = blur.pixelBox(canvas.width, canvas.height, op.area, op.clip, op.blur_size) orelse return true;
    if (b.for_view != canvas.view or i >= b.kept.items.len) return false;
    const scratch = b.scratch orelse return false;
    var w: [blur.max_taps]f32 = undefined;
    const count = blur.weights(op.blur_size, &w);
    const stdev = (@min(op.blur_size, blur.max_taps) - 1) / 2;
    var g: rglvk.BlurGlobals = .{
        .viewport = .{ @floatFromInt(canvas.width), @floatFromInt(canvas.height) },
        .direction = .{ 1, 0 },
        .center = .{ (op.area.min.x + op.area.max.x) / 2, (op.area.min.y + op.area.max.y) / 2 },
        .half = .{ (op.area.max.x - op.area.min.x) / 2 - 2, (op.area.max.y - op.area.min.y) / 2 - 2 },
        .radii = op.corner_radii,
        .scale = w[0],
        .two_variance = 2 * stdev * stdev,
        .count = @intCast(count),
        .mask = 0,
    };
    dev.cmdEndRenderPass(cmd);
    canvas.barrier(dev, cmd, .color_attachment_optimal, .shader_read_only_optimal);

    // across, over the rows the pass down reads
    const reads = area.reads(canvas.width, canvas.height);
    const across: PixelBox = .{ .x0 = area.box.x0, .y0 = reads.y0, .x1 = area.box.x1, .y1 = reads.y1 };
    // only what the pass down reads is cleared and written
    scratch.beginIn(dev, cmd, .{ 0, 0, 0, 0 }, Canvas.rect2D(across));
    scissor(dev, cmd, across);
    pass(dev, cmd, b.across, b.canvas_set, g);
    dev.cmdEndRenderPass(cmd);
    scratch.barrier(dev, cmd, .color_attachment_optimal, .shader_read_only_optimal);

    // down, kept for a frame that puts it back
    const k = &b.kept.items[i];
    k.canvas.beginIn(dev, cmd, .{ 0, 0, 0, 0 }, Canvas.rect2D(area.box));
    scissor(dev, cmd, area.box);
    g.direction = .{ 0, 1 };
    pass(dev, cmd, b.down, b.scratch_set, g);
    dev.cmdEndRenderPass(cmd);
    k.canvas.barrier(dev, cmd, .color_attachment_optimal, .shader_read_only_optimal);
    k.box = area.box;
    // one texel at its full weight
    g.count = 1;
    g.scale = 1;
    g.mask = 1;
    k.globals = g;

    canvas.barrier(dev, cmd, .shader_read_only_optimal, .color_attachment_optimal);
    canvas.begin(dev, cmd, null);
    b.putBack(dev, cmd, i, area.box);
    return true;
}

/// Blur `i`'s last result drawn on the canvas within `within`, in a render
/// pass of it: `record`'s last step, and in place of blurring again after
/// `canPutBack`.
pub fn putBack(b: *const Blur, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, i: usize, within: PixelBox) void {
    const k = &b.kept.items[i];
    const kept_box = k.box orelse return;
    scissor(dev, cmd, kept_box.intersect(within) orelse return);
    pass(dev, cmd, b.onto, k.set, k.globals);
}

fn scissor(dev: vk.DeviceProxy, cmd: vk.CommandBuffer, box: PixelBox) void {
    dev.cmdSetScissor(cmd, 0, &.{Canvas.rect2D(box)});
}

fn pass(dev: vk.DeviceProxy, cmd: vk.CommandBuffer, pipeline: gpu.Pipeline, set: vk.DescriptorSet, g: rglvk.BlurGlobals) void {
    dev.cmdBindPipeline(cmd, .graphics, pipeline.handle);
    dev.cmdBindDescriptorSets(cmd, .graphics, pipeline.layout, 0, (&set)[0..1], null);
    dev.cmdPushConstants(cmd, pipeline.layout, .{ .vertex = true, .fragment = true }, 0, @sizeOf(rglvk.BlurGlobals), &g);
    dev.cmdDraw(cmd, 4, 1, 0, 0);
}
