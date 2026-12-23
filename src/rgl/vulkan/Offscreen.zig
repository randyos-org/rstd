//! Frames drawn on a device with no window (N349): a canvas of the asked
//! size, sRGB, made again when the size changes, drawn by `Renderer` and
//! read back; for benches and for comparing pixels with the software
//! surface. Each `draw` waits for the device. Lives in place, as `Device`.
//! Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const vk = @import("vulkan");
const Canvas = @import("Canvas.zig");
const Device = @import("Device.zig");
const Renderer = @import("Renderer.zig");
const rglvk = @import("__root__.zig");
const RgbaImage = @import("../image.zig").RgbaImage;

const Allocator = std.mem.Allocator;
const Offscreen = @This();

device: Device,
canvas: ?Canvas,
renderer: ?Renderer,
cmd: vk.CommandBuffer,
done: vk.Fence,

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
        break :made c;
    };
    if (o.renderer == null) o.renderer = try Renderer.init(gpa, d.context(), canvas);
    const renderer = if (o.renderer) |*r| r else unreachable;
    try renderer.prepare(gpa, d.context(), canvas, surface);
    try d.dev.resetCommandBuffer(o.cmd, .{});
    try d.dev.beginCommandBuffer(o.cmd, &.{ .flags = .{ .one_time_submit = true } });
    try renderer.record(d.dev, o.cmd, canvas, surface);
    try d.dev.endCommandBuffer(o.cmd);
    const submit = [_]vk.SubmitInfo{.{ .command_buffer_count = 1, .p_command_buffers = (&o.cmd)[0..1] }};
    try d.dev.resetFences(&.{o.done});
    try d.dev.queueSubmit(d.queue, &submit, o.done);
    _ = try d.dev.waitForFences(&.{o.done}, .true, std.math.maxInt(u64));
}

/// The last frame drawn, in RGBA; `NothingDrawn` before the first.
pub fn readback(o: *Offscreen, gpa: Allocator) !RgbaImage {
    const canvas = o.canvas orelse return error.NothingDrawn;
    return canvas.read(o.device.context(), gpa);
}
