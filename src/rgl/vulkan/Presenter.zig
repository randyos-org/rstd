//! A window's frames on Vulkan (N347): its device and swap chain (an sRGB
//! format, FIFO), and the canvas a frame is drawn on (`Renderer`), copied
//! into the swap chain's image and presented. The swap chain is made again
//! when the window's size changes or it goes out of date; a window without
//! area draws nothing. One frame in flight. Lives in place, as `Device`.
//! Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const vk = @import("vulkan");
const gpu = @import("gpu.zig");
const Canvas = @import("Canvas.zig");
const Device = @import("Device.zig");
const Renderer = @import("Renderer.zig");
const Texture = @import("Texture.zig");
const rglvk = @import("__root__.zig");
const RgbaImage = @import("../image.zig").RgbaImage;

const Allocator = std.mem.Allocator;
const Presenter = @This();

device: Device,
format: vk.SurfaceFormatKHR,
swapchain: vk.SwapchainKHR,
images: []vk.Image,
/// The window's size the swap chain was made for.
asked: [2]u32,
canvas: ?Canvas,
renderer: ?Renderer,
cmd: vk.CommandBuffer,
/// Signaled when the frame in flight is done.
done: vk.Fence,
acquired: vk.Semaphore,
/// One per image of the swap chain, which its present waits for.
drawn: []vk.Semaphore,
/// The swap chain is to be made again before the next frame.
stale: bool,
/// The window shows nothing of the frames drawn yet: the next is drawn
/// whether or not anything changed.
fresh: bool,

/// The canvas's format must be drawn on, blended, sampled and copied.
const canvas_features: vk.FormatFeatureFlags = .{ .color_attachment = true, .color_attachment_blend = true, .sampled_image = true, .transfer_src = true, .transfer_dst = true };

/// A window's frames on its device, for `window`; `NoVulkanLoader`,
/// `NoVulkanDevice` and `NoSrgbFormat` where they cannot be had.
pub fn init(p: *Presenter, gpa: Allocator, window: Device.Win32Window) !void {
    try p.device.init(gpa, .{ .window = window });
    errdefer p.device.deinit();
    const d = &p.device;
    const formats = try d.inst.getPhysicalDeviceSurfaceFormatsAllocKHR(d.phys, d.surface, gpa);
    defer gpa.free(formats);
    p.format = pick: for ([_]vk.Format{ .b8g8r8a8_srgb, .r8g8b8a8_srgb }) |want| {
        const props = d.inst.getPhysicalDeviceFormatProperties(d.phys, want);
        if (!props.optimal_tiling_features.contains(canvas_features)) continue;
        for (formats) |f| if (f.format == want and f.color_space == .srgb_nonlinear_khr) break :pick f;
    } else return error.NoSrgbFormat;
    var cmd: [1]vk.CommandBuffer = undefined;
    try d.dev.allocateCommandBuffers(&.{ .command_pool = d.pool, .level = .primary, .command_buffer_count = 1 }, &cmd);
    p.cmd = cmd[0];
    p.done = try d.dev.createFence(&.{ .flags = .{ .signaled = true } }, null);
    errdefer d.dev.destroyFence(p.done, null);
    p.acquired = try d.dev.createSemaphore(&.{}, null);
    p.swapchain = .null;
    p.images = &.{};
    p.drawn = &.{};
    p.asked = .{ 0, 0 };
    p.canvas = null;
    p.renderer = null;
    p.stale = false;
    p.fresh = true;
}

pub fn deinit(p: *Presenter, gpa: Allocator) void {
    const dev = p.device.dev;
    dev.deviceWaitIdle() catch {};
    p.dropSwapchain(gpa);
    p.dropCanvas();
    if (p.renderer) |*r| r.deinit(gpa, dev);
    dev.destroySemaphore(p.acquired, null);
    dev.destroyFence(p.done, null);
    p.device.deinit();
}

/// Whether the next frame is to be drawn though nothing changed.
pub fn wantsFrame(p: *const Presenter) bool {
    return p.fresh or p.stale;
}

pub const Outcome = enum { presented, no_area };

/// Draws `surface`'s ops for a window of `width` by `height` pixels and
/// presents them. `error.DeviceLost` and the driver's other errors leave
/// the window to another way of drawing.
pub fn draw(p: *Presenter, gpa: Allocator, surface: *const rglvk.VkSurface, width: u32, height: u32) !Outcome {
    if (width == 0 or height == 0) return .no_area;
    const d = &p.device;
    _ = try d.dev.waitForFences(&.{p.done}, .true, std.math.maxInt(u64));
    if (p.stale or p.swapchain == .null or p.asked[0] != width or p.asked[1] != height) {
        if (!try p.makeSwapchain(gpa, width, height)) return .no_area;
    }
    const image = acquire: for (0..2) |_| {
        const r = d.dev.acquireNextImageKHR(p.swapchain, std.math.maxInt(u64), p.acquired, .null) catch |err| switch (err) {
            error.OutOfDateKHR => {
                if (!try p.makeSwapchain(gpa, width, height)) return .no_area;
                continue;
            },
            else => return err,
        };
        if (r.result == .suboptimal_khr) p.stale = true;
        break :acquire r.image_index;
    } else return error.OutOfDateKHR;

    const canvas = p.canvas orelse return error.NoCanvas;
    const renderer = if (p.renderer) |*r| r else return error.NoCanvas;
    try renderer.prepare(gpa, d.context(), canvas, surface);
    try d.dev.resetFences(&.{p.done});
    try d.dev.resetCommandBuffer(p.cmd, .{});
    try d.dev.beginCommandBuffer(p.cmd, &.{ .flags = .{ .one_time_submit = true } });
    try renderer.record(d.dev, p.cmd, canvas, surface);
    const target = p.images[image];
    canvas.barrier(d.dev, p.cmd, .color_attachment_optimal, .transfer_src_optimal);
    Texture.barrier(d.dev, p.cmd, target, .undefined, .transfer_dst_optimal);
    const region = [_]vk.ImageCopy{.{
        .src_subresource = Canvas.color_layers,
        .src_offset = .{ .x = 0, .y = 0, .z = 0 },
        .dst_subresource = Canvas.color_layers,
        .dst_offset = .{ .x = 0, .y = 0, .z = 0 },
        .extent = .{ .width = canvas.width, .height = canvas.height, .depth = 1 },
    }};
    d.dev.cmdCopyImage(p.cmd, canvas.image, .transfer_src_optimal, target, .transfer_dst_optimal, &region);
    Texture.barrier(d.dev, p.cmd, target, .transfer_dst_optimal, .present_src_khr);
    canvas.barrier(d.dev, p.cmd, .transfer_src_optimal, .color_attachment_optimal);
    try d.dev.endCommandBuffer(p.cmd);
    const wait_stage = [_]vk.PipelineStageFlags{.{ .all_commands = true }};
    const submit = [_]vk.SubmitInfo{.{
        .wait_semaphore_count = 1,
        .p_wait_semaphores = (&p.acquired)[0..1],
        .p_wait_dst_stage_mask = &wait_stage,
        .command_buffer_count = 1,
        .p_command_buffers = (&p.cmd)[0..1],
        .signal_semaphore_count = 1,
        .p_signal_semaphores = p.drawn[image..][0..1],
    }};
    try d.dev.queueSubmit(d.queue, &submit, p.done);
    const presented = d.dev.queuePresentKHR(d.queue, &.{
        .wait_semaphore_count = 1,
        .p_wait_semaphores = p.drawn[image..][0..1],
        .swapchain_count = 1,
        .p_swapchains = (&p.swapchain)[0..1],
        .p_image_indices = (&image)[0..1],
    }) catch |err| switch (err) {
        // not shown: made again, and the next frame drawn
        error.OutOfDateKHR => {
            p.stale = true;
            p.fresh = true;
            return .presented;
        },
        else => return err,
    };
    if (presented == .suboptimal_khr) p.stale = true;
    p.fresh = false;
    return .presented;
}

/// The last frame drawn, read back: what the window shows, in RGBA.
/// `NothingDrawn` before the first frame.
pub fn readback(p: *Presenter, gpa: Allocator) !RgbaImage {
    const canvas = p.canvas orelse return error.NothingDrawn;
    const d = &p.device;
    _ = try d.dev.waitForFences(&.{p.done}, .true, std.math.maxInt(u64));
    var out: gpu.InstanceBuffer = .{};
    defer out.deinit(d.dev);
    const n = @as(usize, canvas.width) * canvas.height;
    try out.reserve(d.dev, d.mem_props, n * 4, .{ .transfer_dst = true });
    const Copy = struct {
        canvas: Canvas,
        dev: vk.DeviceProxy,
        buf: vk.Buffer,

        fn record(c: @This(), cmd: vk.CommandBuffer) void {
            c.canvas.copyToBuffer(c.dev, cmd, c.buf);
            c.canvas.barrier(c.dev, cmd, .transfer_src_optimal, .color_attachment_optimal);
        }
    };
    try gpu.submitOnce(d.context(), Copy{ .canvas = canvas, .dev = d.dev, .buf = out.buf }, Copy.record);
    var img = try RgbaImage.init(gpa, canvas.width, canvas.height, .blank);
    errdefer img.deinit(gpa);
    const bytes = try out.map(d.dev);
    defer out.unmap(d.dev);
    const blue_first = p.format.format == .b8g8r8a8_srgb;
    for (img.data, 0..) |*px, i| {
        const b = bytes[i * 4 ..][0..4];
        px.* = if (blue_first) .{ .r = b[2], .g = b[1], .b = b[0], .a = b[3] } else .{ .r = b[0], .g = b[1], .b = b[2], .a = b[3] };
    }
    return img;
}

/// The swap chain and the canvas for a window of `width` by `height`, made
/// again; false when the surface has no area (minimized).
fn makeSwapchain(p: *Presenter, gpa: Allocator, width: u32, height: u32) !bool {
    const d = &p.device;
    try d.dev.deviceWaitIdle();
    const caps = try d.inst.getPhysicalDeviceSurfaceCapabilitiesKHR(d.phys, d.surface);
    var extent = caps.current_extent;
    if (extent.width == std.math.maxInt(u32)) extent = .{
        .width = std.math.clamp(width, caps.min_image_extent.width, caps.max_image_extent.width),
        .height = std.math.clamp(height, caps.min_image_extent.height, caps.max_image_extent.height),
    };
    if (extent.width == 0 or extent.height == 0) return false;
    if (!caps.supported_usage_flags.transfer_dst) return error.SwapchainNotCopyable;
    var count = caps.min_image_count + 1;
    if (caps.max_image_count > 0) count = @min(count, caps.max_image_count);
    const swapchain = try d.dev.createSwapchainKHR(&.{
        .surface = d.surface,
        .min_image_count = count,
        .image_format = p.format.format,
        .image_color_space = p.format.color_space,
        .image_extent = extent,
        .image_array_layers = 1,
        .image_usage = .{ .transfer_dst = true },
        .image_sharing_mode = .exclusive,
        .pre_transform = caps.current_transform,
        .composite_alpha = if (caps.supported_composite_alpha.opaque_khr) .{ .opaque_khr = true } else .{ .inherit_khr = true },
        .present_mode = .fifo_khr,
        .clipped = .true,
        .old_swapchain = p.swapchain,
    }, null);
    p.dropSwapchain(gpa);
    p.swapchain = swapchain;
    p.images = try d.dev.getSwapchainImagesAllocKHR(swapchain, gpa);
    p.drawn = try gpa.alloc(vk.Semaphore, p.images.len);
    @memset(p.drawn, .null);
    for (p.drawn) |*s| s.* = try d.dev.createSemaphore(&.{}, null);
    p.asked = .{ width, height };
    p.stale = false;
    p.fresh = true;
    if (p.canvas) |c| if (c.width == extent.width and c.height == extent.height) return true;
    p.dropCanvas();
    const canvas = try Canvas.init(d.dev, d.mem_props, p.format.format, extent.width, extent.height);
    p.canvas = canvas;
    if (p.renderer == null) p.renderer = try Renderer.init(gpa, d.context(), canvas);
    return true;
}

fn dropCanvas(p: *Presenter) void {
    const dev = p.device.dev;
    if (p.renderer) |*r| r.forget(dev);
    if (p.canvas) |c| c.deinit(dev);
    p.canvas = null;
}

fn dropSwapchain(p: *Presenter, gpa: Allocator) void {
    const dev = p.device.dev;
    for (p.drawn) |s| if (s != .null) dev.destroySemaphore(s, null);
    gpa.free(p.drawn);
    p.drawn = &.{};
    gpa.free(p.images);
    p.images = &.{};
    if (p.swapchain != .null) dev.destroySwapchainKHR(p.swapchain, null);
    p.swapchain = .null;
}
