//! A window's frames on Vulkan (N347): its device and swap chain (an sRGB
//! format, FIFO), and the canvas a frame is drawn on (`Renderer`), copied
//! into the swap chain's image and presented. The canvas keeps the last
//! frame, so that a frame may draw only the part that changed; an image of
//! the swap chain takes from the canvas only what changed since it last
//! took a frame (`ImageAges`), and the present says what changed where the
//! device can (`VK_KHR_incremental_present`; #506). The swap chain is made
//! again when the window's size changes or it goes out of date; a window
//! without area draws nothing. One frame in flight. Lives in place, as
//! `Device`. Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vk = @import("vulkan");
const gpu = rstd.rgl.vulkan.gpu;
const Canvas = rstd.rgl.vulkan.gpu.Canvas;
const Device = rstd.rgl.vulkan.gpu.Device;
const ImageAges = rstd.rgl.vulkan.ImageAges;
const Renderer = rstd.rgl.vulkan.gpu.Renderer;
const Texture = rstd.rgl.vulkan.gpu.Texture;
const rglvk = rstd.rgl.vulkan;
const RgbaImage = @import("../image.zig").RgbaImage;
const PixelBox = rstd.rgl.rect.PixelBox;

const Allocator = std.mem.Allocator;
const Presenter = @This();

device: Device,
format: vk.SurfaceFormatKHR = .{ .format = .undefined, .color_space = .srgb_nonlinear_khr },
swapchain: vk.SwapchainKHR = .null,
images: []vk.Image = &.{},
/// The window's size the swap chain was made for.
asked: [2]u32 = .{ 0, 0 },
canvas: ?Canvas = null,
renderer: ?Renderer = null,
cmd: vk.CommandBuffer = undefined,
/// Signaled when the frame in flight is done.
done: vk.Fence = .null,
acquired: vk.Semaphore = .null,
/// One per image of the swap chain, which its present waits for.
drawn: []vk.Semaphore = &.{},
/// The swap chain is to be made again before the next frame.
stale: bool = false,
/// The window is to show the whole canvas again: the next frame is
/// presented whether or not anything changed.
fresh: bool = true,
/// The canvas holds the last frame drawn.
kept: bool = false,
ages: ImageAges = .{},
/// The swap chain's images can be read, for `captureShown`.
readable: bool = false,
/// The next frame's image, as presented, is copied into `shown`.
capture: enum { none, asked, taken } = .none,
shown: gpu.InstanceBuffer = .{},

/// The canvas's format must be drawn on, blended, sampled and copied.
const canvas_features: vk.FormatFeatureFlags = .{ .color_attachment = true, .color_attachment_blend = true, .sampled_image = true, .transfer_src = true, .transfer_dst = true };

/// A window's frames on its device, for `window`; `NoVulkanLoader`,
/// `NoVulkanDevice` and `NoSrgbFormat` where they cannot be had.
pub fn init(p: *Presenter, gpa: Allocator, window: Device.Win32Window) !void {
    p.* = .{ .device = undefined };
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
}

pub fn deinit(p: *Presenter, gpa: Allocator) void {
    const dev = p.device.dev;
    dev.deviceWaitIdle() catch {};
    p.shown.deinit(dev);
    p.dropSwapchain(gpa);
    p.dropCanvas();
    if (p.renderer) |*r| r.deinit(gpa, dev);
    dev.destroySemaphore(p.acquired, null);
    dev.destroyFence(p.done, null);
    p.device.deinit();
}

/// Whether the next frame is to be presented though nothing changed.
pub fn wantsFrame(p: *const Presenter) bool {
    return p.fresh or p.stale or p.capture == .asked;
}

/// The window is to show the whole canvas again (Windows asks for it to be
/// painted): the next frame copies all of it and presents it.
pub fn showAll(p: *Presenter) void {
    p.fresh = true;
    p.ages.forget();
}

pub const Outcome = enum { presented, no_area };

/// Draws `surface`'s ops for a window of `width` by `height` pixels and
/// presents them. `error.DeviceLost` and the driver's other errors leave
/// the window to another way of drawing.
pub fn draw(p: *Presenter, gpa: Allocator, surface: *const rglvk.VkSurface, width: u32, height: u32) !Outcome {
    return p.drawRegion(gpa, surface, width, height, .all);
}

/// As `draw`, within `region` over the last frame the canvas keeps (all of
/// it where it keeps none, or where `Renderer.prepare` says so); null for
/// a frame where nothing changed, which only shows the canvas, drawing
/// `surface` whole where the canvas keeps no frame.
pub fn drawRegion(p: *Presenter, gpa: Allocator, surface: *const rglvk.VkSurface, width: u32, height: u32, region: ?Renderer.Region) !Outcome {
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
    const whole: PixelBox = .{ .x0 = 0, .y0 = 0, .x1 = canvas.width, .y1 = canvas.height };
    var drawn: ?Renderer.Region = if (p.kept) region else .all;
    if (drawn) |want| drawn = try renderer.prepare(gpa, d.context(), canvas, surface, want);
    if (p.capture == .asked) try p.shown.reserve(d.dev, d.mem_props, @as(usize, canvas.width) * canvas.height * 4, .{ .transfer_dst = true });
    try d.dev.resetFences(&.{p.done});
    try d.dev.resetCommandBuffer(p.cmd, .{});
    try d.dev.beginCommandBuffer(p.cmd, &.{ .flags = .{ .one_time_submit = true } });
    p.kept = false;
    if (drawn) |r| try renderer.record(d.dev, p.cmd, canvas, surface, r);
    const changed: ?PixelBox = if (drawn) |r| switch (r) {
        .all => whole,
        .part => |part| part.box,
    } else null;
    p.ages.next(changed);
    const target = p.images[image];
    if (p.ages.behind(image, whole)) |box| {
        canvas.barrier(d.dev, p.cmd, .color_attachment_optimal, .transfer_src_optimal);
        Texture.barrier(d.dev, p.cmd, target, if (p.ages.shows(image)) .present_src_khr else .undefined, .transfer_dst_optimal);
        const offset: vk.Offset3D = .{ .x = @intCast(box.x0), .y = @intCast(box.y0), .z = 0 };
        const copy = [_]vk.ImageCopy{.{
            .src_subresource = Canvas.color_layers,
            .src_offset = offset,
            .dst_subresource = Canvas.color_layers,
            .dst_offset = offset,
            .extent = .{ .width = box.x1 - box.x0, .height = box.y1 - box.y0, .depth = 1 },
        }};
        d.dev.cmdCopyImage(p.cmd, canvas.image, .transfer_src_optimal, target, .transfer_dst_optimal, &copy);
        Texture.barrier(d.dev, p.cmd, target, .transfer_dst_optimal, .present_src_khr);
        canvas.barrier(d.dev, p.cmd, .transfer_src_optimal, .color_attachment_optimal);
    }
    // else it shows this frame already, in `present_src_khr`
    const capturing = p.capture == .asked;
    if (capturing) p.copyShown(target, canvas.width, canvas.height);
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
    p.kept = true;
    p.ages.take(image);
    if (capturing) p.capture = .taken;

    // what changed since the last image presented, unless all is shown again
    const rect: [1]vk.RectLayerKHR = if (changed) |c| .{.{ .offset = .{ .x = @intCast(c.x0), .y = @intCast(c.y0) }, .extent = .{ .width = c.x1 - c.x0, .height = c.y1 - c.y0 }, .layer = 0 }} else undefined;
    const regions = [_]vk.PresentRegionKHR{.{ .rectangle_count = if (changed != null) 1 else 0, .p_rectangles = &rect }};
    const present_regions: vk.PresentRegionsKHR = .{ .swapchain_count = 1, .p_regions = &regions };
    const presented = d.dev.queuePresentKHR(d.queue, &.{
        .p_next = if (d.incremental_present and !p.fresh and changed != null) @ptrCast(&present_regions) else null,
        .wait_semaphore_count = 1,
        .p_wait_semaphores = p.drawn[image..][0..1],
        .swapchain_count = 1,
        .p_swapchains = (&p.swapchain)[0..1],
        .p_image_indices = (&image)[0..1],
    }) catch |err| switch (err) {
        // not shown: made again, and the next frame drawn
        error.OutOfDateKHR => {
            p.stale = true;
            p.showAll();
            return .presented;
        },
        else => return err,
    };
    if (presented == .suboptimal_khr) p.stale = true;
    p.fresh = false;
    return .presented;
}

/// The last frame drawn, read back from the canvas: what the window shows,
/// in RGBA. `NothingDrawn` before the first frame.
pub fn readback(p: *Presenter, gpa: Allocator) !RgbaImage {
    const canvas = p.canvas orelse return error.NothingDrawn;
    const d = &p.device;
    _ = try d.dev.waitForFences(&.{p.done}, .true, std.math.maxInt(u64));
    return canvas.read(d.context(), gpa);
}

/// Asks for the next frame's image of the swap chain, as it is presented,
/// to be kept for `takeShown`; `NotReadable` where the swap chain's images
/// cannot be copied from.
pub fn captureShown(p: *Presenter) error{NotReadable}!void {
    if (!p.readable) return error.NotReadable;
    p.capture = .asked;
}

/// The image `captureShown` asked for, in RGBA, once a frame presented it;
/// null before.
pub fn takeShown(p: *Presenter, gpa: Allocator) !?RgbaImage {
    if (p.capture != .taken) return null;
    const canvas = p.canvas orelse return null;
    const d = &p.device;
    _ = try d.dev.waitForFences(&.{p.done}, .true, std.math.maxInt(u64));
    p.capture = .none;
    var img = try RgbaImage.init(gpa, canvas.width, canvas.height, .blank);
    errdefer img.deinit(gpa);
    const bytes = try p.shown.map(d.dev);
    defer p.shown.unmap(d.dev);
    Canvas.toRgba(bytes, p.format.format, &img);
    return img;
}

/// `target`, an image of the swap chain in `present_src_khr`, copied into
/// `shown` and left as it was.
fn copyShown(p: *Presenter, target: vk.Image, width: u32, height: u32) void {
    const dev = p.device.dev;
    Texture.barrier(dev, p.cmd, target, .present_src_khr, .transfer_src_optimal);
    const region = [_]vk.BufferImageCopy{.{
        .buffer_offset = 0,
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = Canvas.color_layers,
        .image_offset = .{ .x = 0, .y = 0, .z = 0 },
        .image_extent = .{ .width = width, .height = height, .depth = 1 },
    }};
    dev.cmdCopyImageToBuffer(p.cmd, target, .transfer_src_optimal, p.shown.buf, &region);
    Texture.barrier(dev, p.cmd, target, .transfer_src_optimal, .present_src_khr);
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
    p.readable = caps.supported_usage_flags.transfer_src;
    var count = caps.min_image_count + 1;
    if (caps.max_image_count > 0) count = @min(count, caps.max_image_count);
    const swapchain = try d.dev.createSwapchainKHR(&.{
        .surface = d.surface,
        .min_image_count = count,
        .image_format = p.format.format,
        .image_color_space = p.format.color_space,
        .image_extent = extent,
        .image_array_layers = 1,
        .image_usage = .{ .transfer_dst = true, .transfer_src = p.readable },
        .image_sharing_mode = .exclusive,
        .pre_transform = caps.current_transform,
        .composite_alpha = if (caps.supported_composite_alpha.opaque_khr) .{ .opaque_khr = true } else .{ .inherit_khr = true },
        .present_mode = .fifo_khr,
        // every pixel of an image kept, as a frame copies only what changed
        .clipped = .false,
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
    p.showAll();
    if (p.capture == .taken) p.capture = .none;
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
    p.kept = false;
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
