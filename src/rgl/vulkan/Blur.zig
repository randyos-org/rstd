//! `VkSurface`'s blurs on the device (N345), as `rgl.blur` blurs on the
//! software surface: across, the canvas read into a float scratch image;
//! down, the scratch read back onto the canvas inside the area's mask
//! (`shaders/blur.zig`). Both read a texel at a time through a nearest
//! sampler that clamps to the edges. Each blur's result is kept in an
//! image of its own, and put back in its place on a frame that draws only
//! part of the canvas and leaves what it reads as it was (#506), as
//! `Damage` does on the software surface. `prepare` once the canvas is
//! known, `record` or `putBack` between two render passes of it. Analyzed
//! only with `-Dvulkan`, as `gpu.zig`.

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
/// Onto the canvas, straight alpha: 0 outside the mask keeps the canvas.
down: gpu.Pipeline,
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
    /// Where it holds the result; null before the first.
    box: ?PixelBox = null,
};

pub fn create(dev: vk.DeviceProxy, canvas_pass: vk.RenderPass) !Blur {
    const scratch_pass = try Canvas.renderPass(dev, scratch_format, .clear, .undefined);
    errdefer dev.destroyRenderPass(scratch_pass, null);
    const options: gpu.PipelineOptions = .{ .blend = .none, .push_size = @sizeOf(rglvk.BlurGlobals) };
    const across = try gpu.createPipelineWith(dev, scratch_pass, shaders.blur_vert, shaders.blur_frag, &.{}, 0, true, options);
    errdefer across.deinit(dev);
    var down_options = options;
    down_options.blend = .straight;
    const down = try gpu.createPipelineWith(dev, canvas_pass, shaders.blur_vert, shaders.blur_frag, &.{}, 0, true, down_options);
    errdefer down.deinit(dev);
    const sampler = try Texture.sampler(dev, .nearest, .clamp_to_edge);
    return .{ .across = across, .down = down, .scratch_pass = scratch_pass, .sampler = sampler };
}

pub fn deinit(b: *Blur, gpa: Allocator, dev: vk.DeviceProxy) void {
    b.forget(dev);
    b.kept.deinit(gpa);
    dev.destroySampler(b.sampler, null);
    b.down.deinit(dev);
    b.across.deinit(dev);
    dev.destroyRenderPass(b.scratch_pass, null);
}

/// Drops what was made for the last canvas, before it is destroyed.
pub fn forget(b: *Blur, dev: vk.DeviceProxy) void {
    if (b.pool != .null) dev.destroyDescriptorPool(b.pool, null);
    if (b.scratch) |s| s.deinit(dev);
    for (b.kept.items) |k| k.canvas.deinit(dev);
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
    while (b.kept.items.len < count) b.kept.appendAssumeCapacity(.{ .canvas = try Canvas.init(dev, ctx.mem_props, canvas.format, canvas.width, canvas.height) });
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

    canvas.barrier(dev, cmd, .shader_read_only_optimal, .color_attachment_optimal);
    canvas.begin(dev, cmd, null);
    scissor(dev, cmd, area.box);
    g.direction = .{ 0, 1 };
    g.mask = 1;
    pass(dev, cmd, b.down, b.scratch_set, g);

    // kept, for a frame that puts it back
    const k = &b.kept.items[i];
    dev.cmdEndRenderPass(cmd);
    canvas.barrier(dev, cmd, .color_attachment_optimal, .transfer_src_optimal);
    k.canvas.barrier(dev, cmd, .undefined, .transfer_dst_optimal);
    copyBox(dev, cmd, canvas, k.canvas, area.box);
    k.canvas.barrier(dev, cmd, .transfer_dst_optimal, .transfer_src_optimal);
    canvas.barrier(dev, cmd, .transfer_src_optimal, .color_attachment_optimal);
    k.box = area.box;
    canvas.begin(dev, cmd, null);
    return true;
}

/// Blur `i`'s last result put back on `canvas` within `within`, in place of
/// blurring again, as `record` leaves the canvas; only after `canPutBack`.
pub fn putBack(b: *const Blur, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, canvas: Canvas, i: usize, within: PixelBox) void {
    const k = b.kept.items[i];
    const kept_box = k.box orelse return;
    const box = kept_box.intersect(within) orelse return;
    dev.cmdEndRenderPass(cmd);
    canvas.barrier(dev, cmd, .color_attachment_optimal, .transfer_dst_optimal);
    copyBox(dev, cmd, k.canvas, canvas, box);
    canvas.barrier(dev, cmd, .transfer_dst_optimal, .color_attachment_optimal);
    canvas.begin(dev, cmd, null);
}

/// `box` of `from`, in `transfer_src_optimal`, copied to the same place of
/// `to`, in `transfer_dst_optimal`.
fn copyBox(dev: vk.DeviceProxy, cmd: vk.CommandBuffer, from: Canvas, to: Canvas, box: PixelBox) void {
    const offset: vk.Offset3D = .{ .x = @intCast(box.x0), .y = @intCast(box.y0), .z = 0 };
    const region = [_]vk.ImageCopy{.{
        .src_subresource = Canvas.color_layers,
        .src_offset = offset,
        .dst_subresource = Canvas.color_layers,
        .dst_offset = offset,
        .extent = .{ .width = box.x1 - box.x0, .height = box.y1 - box.y0, .depth = 1 },
    }};
    dev.cmdCopyImage(cmd, from.image, .transfer_src_optimal, to.image, .transfer_dst_optimal, &region);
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
