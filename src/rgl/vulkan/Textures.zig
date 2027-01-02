//! The textures a `VkSurface`'s groups draw with, on the device (N344): one
//! per `RgbaImage`, found by its address, uploaded again when its size or
//! its pixels' hash change, and dropped once no frame has used it for
//! `keep_frames`; an image with a stamp (`RgbaImage.touch`) is uploaded again
//! when its stamp changes, without the hash. The pixels go up as they are, sRGB-encoded, and the rect
//! shader decodes them, as `rect.zig` filters encoded texels. Analyzed only
//! with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vk = @import("vulkan");
const gpu = rstd.rgl.vulkan.gpu;
const Texture = rstd.rgl.vulkan.gpu.Texture;
const rglvk = rstd.rgl.vulkan;
const RgbaImage = @import("../image.zig").RgbaImage;
const sample = @import("../three/sample.zig");

const Allocator = std.mem.Allocator;
const Textures = @This();

/// Frames a texture stays without being drawn.
pub const keep_frames = 120;

const Entry = struct {
    image: *const RgbaImage,
    width: u32,
    height: u32,
    hash: u64,
    texture: Texture,
    /// Its own two sets, by `sample.Filter`.
    pool: vk.DescriptorPool,
    sets: [2]vk.DescriptorSet,
    /// The frame that last drew it.
    used: u64,
};

entries: std.ArrayList(Entry) = .empty,
frame: u64 = 0,

pub fn deinit(t: *Textures, gpa: Allocator, dev: vk.DeviceProxy) void {
    for (t.entries.items) |e| drop(dev, e);
    t.entries.deinit(gpa);
}

fn drop(dev: vk.DeviceProxy, e: Entry) void {
    dev.destroyDescriptorPool(e.pool, null);
    e.texture.deinit(dev);
}

/// Its stamp where its owner keeps one, else its pixels' hash.
fn hashOf(img: *const RgbaImage) u64 {
    return img.stamp orelse std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(img.data));
}

/// Puts every texture `surface`'s ops draw with on the device, for
/// `pipeline` (the rect pipeline) with `samplers` by filter, and drops the
/// ones unused for `keep_frames`. The last frame's commands must be done.
pub fn prepare(t: *Textures, gpa: Allocator, ctx: Texture.Context, surface: *const rglvk.VkSurface, pipeline: gpu.Pipeline, samplers: [2]vk.Sampler) !void {
    t.frame += 1;
    for (surface.ops.items) |op| switch (op) {
        .rects => |o| if (o.group.texture) |img| try t.put(gpa, ctx, img, pipeline, samplers),
        .blur => {},
    };
    var i: usize = 0;
    while (i < t.entries.items.len) {
        const e = t.entries.items[i];
        if (t.frame - e.used > keep_frames) {
            drop(ctx.dev, e);
            _ = t.entries.swapRemove(i);
        } else i += 1;
    }
}

fn put(t: *Textures, gpa: Allocator, ctx: Texture.Context, img: *const RgbaImage, pipeline: gpu.Pipeline, samplers: [2]vk.Sampler) !void {
    if (img.width == 0 or img.height == 0) return error.EmptyTexture;
    const index = t.find(img);
    if (index) |i| {
        const e = &t.entries.items[i];
        if (e.used == t.frame) return;
        e.used = t.frame;
        const hash = hashOf(img);
        if (e.width == img.width and e.height == img.height) {
            if (e.hash == hash) return;
            try e.texture.upload(ctx, std.mem.sliceAsBytes(img.data));
            e.hash = hash;
            return;
        }
        // a new size: made again below
        drop(ctx.dev, e.*);
        _ = t.entries.swapRemove(i);
    }
    try t.entries.ensureUnusedCapacity(gpa, 1);
    const texture = try Texture.create(ctx, .r8g8b8a8_unorm, img.width, img.height, std.mem.sliceAsBytes(img.data));
    errdefer texture.deinit(ctx.dev);
    const pool = try Texture.descriptorPool(ctx.dev, 2);
    errdefer ctx.dev.destroyDescriptorPool(pool, null);
    var sets: [2]vk.DescriptorSet = undefined;
    for (&sets, samplers) |*s, with| s.* = try texture.descriptorSet(ctx.dev, pool, pipeline, with);
    t.entries.appendAssumeCapacity(.{ .image = img, .width = img.width, .height = img.height, .hash = hashOf(img), .texture = texture, .pool = pool, .sets = sets, .used = t.frame });
}

fn find(t: *const Textures, img: *const RgbaImage) ?usize {
    for (t.entries.items, 0..) |e, i| if (e.image == img) return i;
    return null;
}

/// The set and size `img` draws with under `filter`, as `prepare` left it.
pub fn get(t: *const Textures, img: *const RgbaImage, filter: sample.Filter) ?struct { set: vk.DescriptorSet, size: [2]f32 } {
    const i = t.find(img) orelse return null;
    const e = t.entries.items[i];
    return .{ .set = e.sets[@backingInt(filter)], .size = .{ @floatFromInt(e.width), @floatFromInt(e.height) } };
}
