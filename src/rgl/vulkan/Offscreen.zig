//! Frames drawn on a device with no window (N349): a canvas of the asked
//! size, sRGB, made again when the size changes, drawn by `Renderer` and
//! read back; for benches and for comparing pixels with the software
//! surface. The canvas keeps the last frame, so that the next may draw
//! only a part (#506). Each `draw` waits for the device; `submitRegion`
//! and `wait` do so apart, to time what the caller spends. Lives in place,
//! as `Device`. Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vk = @import("vulkan");
const Canvas = rstd.rgl.vulkan.gpu.Canvas;
const Device = rstd.rgl.vulkan.gpu.Device;
const Renderer = rstd.rgl.vulkan.gpu.Renderer;
const rglvk = rstd.rgl.vulkan;
const RgbaImage = @import("../image.zig").RgbaImage;

const Allocator = std.mem.Allocator;
const Offscreen = @This();

device: Device,
canvas: ?Canvas,
renderer: ?Renderer,
cmd: vk.CommandBuffer,
done: vk.Fence,
/// The canvas holds the last frame drawn.
kept: bool,

const format: vk.Format = .r8g8b8a8_srgb;

/// `NoVulkanLoader` and `NoVulkanDevice` where they cannot be had.
pub fn init(o: *Offscreen, gpa: Allocator, name: [*:0]const u8) !void {
    try o.device.init(gpa, .{ .name = name });
    errdefer o.device.deinit();
    const d = &o.device;
    var cmd: [1]vk.CommandBuffer = undefined;
    try d.dev.allocateCommandBuffers(&.{ .command_pool = d.pool, .level = .primary, .command_buffer_count = 1 }, &cmd);
    o.cmd = cmd[0];
    o.done = try d.dev.createFence(&.{}, null);
    o.canvas = null;
    o.renderer = null;
    o.kept = false;
}

pub fn deinit(o: *Offscreen, gpa: Allocator) void {
    const dev = o.device.dev;
    dev.deviceWaitIdle() catch {};
    if (o.renderer) |*r| r.deinit(gpa, dev);
    if (o.canvas) |c| c.deinit(dev);
    dev.destroyFence(o.done, null);
    o.device.deinit();
}

/// Draws `surface`'s ops on a `width` by `height` canvas and waits until
/// the device has drawn them.
pub fn draw(o: *Offscreen, gpa: Allocator, surface: *const rglvk.VkSurface, width: u32, height: u32) !void {
    return o.drawRegion(gpa, surface, width, height, .all);
}

/// Draws `surface`'s ops within `region` of a `width` by `height` canvas,
/// over the last frame (all of them where the canvas holds none, or where
/// `Renderer.prepare` says so), and waits until the device has drawn them.
pub fn drawRegion(o: *Offscreen, gpa: Allocator, surface: *const rglvk.VkSurface, width: u32, height: u32, region: Renderer.Region) !void {
    try o.submitRegion(gpa, surface, width, height, region);
    try o.wait();
}

/// `drawRegion` without the wait: `wait` comes before the next frame.
pub fn submitRegion(o: *Offscreen, gpa: Allocator, surface: *const rglvk.VkSurface, width: u32, height: u32, region: Renderer.Region) !void {
    if (width == 0 or height == 0) return error.NoArea;
    const d = &o.device;
    if (o.canvas) |c| if (c.width != width or c.height != height) {
        if (o.renderer) |*r| r.forget(d.dev);
        c.deinit(d.dev);
        o.canvas = null;
    };
    const canvas = o.canvas orelse made: {
        const c = try Canvas.init(d.dev, d.mem_props, format, width, height);
        o.canvas = c;
        o.kept = false;
        break :made c;
    };
    if (o.renderer == null) o.renderer = try Renderer.init(gpa, d.context(), canvas);
    const renderer = if (o.renderer) |*r| r else unreachable;
    const drawn = try renderer.prepare(gpa, d.context(), canvas, surface, if (o.kept) region else .all);
    o.kept = false;
    try d.dev.resetCommandBuffer(o.cmd, .{});
    try d.dev.beginCommandBuffer(o.cmd, &.{ .flags = .{ .one_time_submit = true } });
    try renderer.record(d.dev, o.cmd, canvas, surface, drawn);
    try d.dev.endCommandBuffer(o.cmd);
    const submit = [_]vk.SubmitInfo{.{ .command_buffer_count = 1, .p_command_buffers = (&o.cmd)[0..1] }};
    try d.dev.resetFences(&.{o.done});
    try d.dev.queueSubmit(d.queue, &submit, o.done);
    o.kept = true;
}

/// Waits until the device has drawn the frame `submitRegion` gave it.
pub fn wait(o: *Offscreen) !void {
    _ = try o.device.dev.waitForFences(&.{o.done}, .true, std.math.maxInt(u64));
}

/// The last frame drawn, in RGBA; `NothingDrawn` before the first.
pub fn readback(o: *Offscreen, gpa: Allocator) !RgbaImage {
    const canvas = o.canvas orelse return error.NothingDrawn;
    return canvas.read(o.device.context(), gpa);
}
