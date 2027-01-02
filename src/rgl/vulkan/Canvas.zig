//! The image a frame is drawn into (N258): a color image of one format and
//! size, which the blur samples and a caller copies out (to a swap chain's
//! image, or to a buffer to read back), with a render pass that clears it
//! and one that keeps it, both ending in `color_attachment_optimal`.
//! Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vk = @import("vulkan");
const gpu = rstd.rgl.vulkan.gpu;
const Texture = rstd.rgl.vulkan.gpu.Texture;
const RgbaImage = @import("../image.zig").RgbaImage;
const PixelBox = rstd.rgl.rect.PixelBox;

const Canvas = @This();

image: vk.Image,
mem: vk.DeviceMemory,
view: vk.ImageView,
format: vk.Format,
width: u32,
height: u32,
/// Clears the image first; its layout before is not kept.
clear_pass: vk.RenderPass,
/// Draws over what the image holds, in `color_attachment_optimal`.
load_pass: vk.RenderPass,
framebuffer: vk.Framebuffer,

const color_range: vk.ImageSubresourceRange = .{ .aspect_mask = .{ .color = true }, .base_mip_level = 0, .level_count = 1, .base_array_layer = 0, .layer_count = 1 };
pub const color_layers: vk.ImageSubresourceLayers = .{ .aspect_mask = .{ .color = true }, .mip_level = 0, .base_array_layer = 0, .layer_count = 1 };

/// A `width` by `height` canvas of `format`, which must be a color format
/// that can be drawn on, sampled and copied.
pub fn init(dev: vk.DeviceProxy, mem_props: vk.PhysicalDeviceMemoryProperties, format: vk.Format, width: u32, height: u32) !Canvas {
    const image = try dev.createImage(&.{
        .image_type = .@"2d",
        .format = format,
        .extent = .{ .width = width, .height = height, .depth = 1 },
        .mip_levels = 1,
        .array_layers = 1,
        .samples = .{ .@"1" = true },
        .tiling = .optimal,
        .usage = .{ .color_attachment = true, .sampled = true, .transfer_src = true, .transfer_dst = true },
        .sharing_mode = .exclusive,
        .initial_layout = .undefined,
    }, null);
    errdefer dev.destroyImage(image, null);
    const reqs = dev.getImageMemoryRequirements(image);
    const kind = gpu.findMemoryType(mem_props, reqs, .{ .device_local = true }) orelse return error.NoSuitableMemoryType;
    const mem = try dev.allocateMemory(&.{ .allocation_size = reqs.size, .memory_type_index = kind }, null);
    errdefer dev.freeMemory(mem, null);
    try dev.bindImageMemory(image, mem, 0);
    const view = try dev.createImageView(&.{
        .image = image,
        .view_type = .@"2d",
        .format = format,
        .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
        .subresource_range = color_range,
    }, null);
    errdefer dev.destroyImageView(view, null);
    const clear_pass = try renderPass(dev, format, .clear, .undefined);
    errdefer dev.destroyRenderPass(clear_pass, null);
    const load_pass = try renderPass(dev, format, .load, .color_attachment_optimal);
    errdefer dev.destroyRenderPass(load_pass, null);
    const framebuffer = try dev.createFramebuffer(&.{
        .render_pass = clear_pass,
        .attachment_count = 1,
        .p_attachments = (&view)[0..1],
        .width = width,
        .height = height,
        .layers = 1,
    }, null);
    return .{ .image = image, .mem = mem, .view = view, .format = format, .width = width, .height = height, .clear_pass = clear_pass, .load_pass = load_pass, .framebuffer = framebuffer };
}

pub fn deinit(c: Canvas, dev: vk.DeviceProxy) void {
    dev.destroyFramebuffer(c.framebuffer, null);
    dev.destroyRenderPass(c.load_pass, null);
    dev.destroyRenderPass(c.clear_pass, null);
    dev.destroyImageView(c.view, null);
    dev.destroyImage(c.image, null);
    dev.freeMemory(c.mem, null);
}

/// A render pass of one color attachment of `format`, loaded with `load`
/// from `initial`, ending in `color_attachment_optimal`.
pub fn renderPass(dev: vk.DeviceProxy, format: vk.Format, load: vk.AttachmentLoadOp, initial: vk.ImageLayout) !vk.RenderPass {
    const attachment = [_]vk.AttachmentDescription{.{
        .format = format,
        .samples = .{ .@"1" = true },
        .load_op = load,
        .store_op = .store,
        .stencil_load_op = .dont_care,
        .stencil_store_op = .dont_care,
        .initial_layout = initial,
        .final_layout = .color_attachment_optimal,
    }};
    const ref = [_]vk.AttachmentReference{.{ .attachment = 0, .layout = .color_attachment_optimal }};
    const subpass = [_]vk.SubpassDescription{.{ .pipeline_bind_point = .graphics, .color_attachment_count = 1, .p_color_attachments = &ref }};
    return dev.createRenderPass(&.{ .attachment_count = 1, .p_attachments = &attachment, .subpass_count = 1, .p_subpasses = &subpass }, null);
}

/// The whole canvas, as a scissor or a render area.
pub fn area(c: Canvas) vk.Rect2D {
    return .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = c.width, .height = c.height } };
}

/// `box`, as a scissor or a render area.
pub fn rect2D(box: PixelBox) vk.Rect2D {
    return .{ .offset = .{ .x = @intCast(box.x0), .y = @intCast(box.y0) }, .extent = .{ .width = box.x1 - box.x0, .height = box.y1 - box.y0 } };
}

/// Inside a render pass on the canvas: `box` cleared to `clear` (linear
/// light, straight alpha), as `begin` clears all of it.
pub fn clearBox(dev: vk.DeviceProxy, cmd: vk.CommandBuffer, box: PixelBox, clear: [4]f32) void {
    const what = [_]vk.ClearAttachment{.{ .aspect_mask = .{ .color = true }, .color_attachment = 0, .clear_value = .{ .color = .{ .float_32 = clear } } }};
    dev.cmdClearAttachments(cmd, &what, &.{.{ .rect = rect2D(box), .base_array_layer = 0, .layer_count = 1 }});
}

/// Begins a render pass on the canvas: cleared to `clear` (linear light,
/// straight alpha) when given, else drawn over; the whole canvas the
/// viewport and the scissor.
pub fn begin(c: Canvas, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, clear: ?[4]f32) void {
    c.beginIn(dev, cmd, clear, c.area());
}

/// As `begin`, the pass drawing only within `within`, which alone is
/// cleared; the rest of the canvas is kept, or undefined for a canvas
/// whose layout before was not kept.
pub fn beginIn(c: Canvas, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, clear: ?[4]f32, within: vk.Rect2D) void {
    const values = [_]vk.ClearValue{.{ .color = .{ .float_32 = clear orelse @splat(0) } }};
    dev.cmdBeginRenderPass(cmd, &.{
        .render_pass = if (clear != null) c.clear_pass else c.load_pass,
        .framebuffer = c.framebuffer,
        .render_area = within,
        .clear_value_count = 1,
        .p_clear_values = &values,
    }, .@"inline");
    const viewport = [_]vk.Viewport{.{ .x = 0, .y = 0, .width = @floatFromInt(c.width), .height = @floatFromInt(c.height), .min_depth = 0, .max_depth = 1 }};
    dev.cmdSetViewport(cmd, 0, &viewport);
    dev.cmdSetScissor(cmd, 0, &.{c.area()});
}

/// A layout change of the canvas, after every earlier command.
pub fn barrier(c: Canvas, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, from: vk.ImageLayout, to: vk.ImageLayout) void {
    Texture.barrier(dev, cmd, c.image, from, to);
}

/// After the last render pass: the canvas copied into `out`, rows packed,
/// left in `transfer_src_optimal`.
pub fn copyToBuffer(c: Canvas, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, out: vk.Buffer) void {
    c.barrier(dev, cmd, .color_attachment_optimal, .transfer_src_optimal);
    const region = [_]vk.BufferImageCopy{.{
        .buffer_offset = 0,
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = color_layers,
        .image_offset = .{ .x = 0, .y = 0, .z = 0 },
        .image_extent = .{ .width = c.width, .height = c.height, .depth = 1 },
    }};
    dev.cmdCopyImageToBuffer(cmd, c.image, .transfer_src_optimal, out, &region);
}

/// What the canvas holds, read back in RGBA once the queue has drawn it
/// (the caller waits for its frame first); left in `color_attachment_optimal`.
pub fn read(c: Canvas, ctx: Texture.Context, gpa: std.mem.Allocator) !RgbaImage {
    var out: gpu.InstanceBuffer = .{};
    defer out.deinit(ctx.dev);
    const n = @as(usize, c.width) * c.height;
    try out.reserve(ctx.dev, ctx.mem_props, n * 4, .{ .transfer_dst = true });
    const Copy = struct {
        canvas: Canvas,
        dev: vk.DeviceProxy,
        buf: vk.Buffer,

        fn record(k: @This(), cmd: vk.CommandBuffer) void {
            k.canvas.copyToBuffer(k.dev, cmd, k.buf);
            k.canvas.barrier(k.dev, cmd, .transfer_src_optimal, .color_attachment_optimal);
        }
    };
    try gpu.submitOnce(ctx, Copy{ .canvas = c, .dev = ctx.dev, .buf = out.buf }, Copy.record);
    var img = try RgbaImage.init(gpa, c.width, c.height, .blank);
    errdefer img.deinit(gpa);
    const bytes = try out.map(ctx.dev);
    defer out.unmap(ctx.dev);
    toRgba(bytes, c.format, &img);
    return img;
}

/// `bytes`, packed rows of an image of `format` (RGBA or BGRA, 8 bits a
/// channel), into `img` of its size.
pub fn toRgba(bytes: []const u8, format: vk.Format, img: *RgbaImage) void {
    const blue_first = format == .b8g8r8a8_srgb or format == .b8g8r8a8_unorm;
    for (img.data, 0..) |*px, i| {
        const b = bytes[i * 4 ..][0..4];
        px.* = if (blue_first) .{ .r = b[2], .g = b[1], .b = b[0], .a = b[3] } else .{ .r = b[0], .g = b[1], .b = b[2], .a = b[3] };
    }
}
