//! A `VkSurface`'s triangles on the GPU (#1109), drawn as `three.drawTriangles`
//! draws them on sw: one vertex buffer, a pipeline per culling and depth
//! choice, and a texture and sampler per run (a white texel when it has no
//! texture). Depth is tested and written only where the caller's render pass
//! has a depth attachment, cleared to 1 as sw's buffer is. One per frame in
//! flight, as `SurfaceDraws`: `prepare` before the render pass (it uploads),
//! `record` inside it, `release` once the frame's fence has signaled.
//! Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const vk = @import("vulkan");
const gpu = @import("gpu.zig");
const rglvk = @import("__root__.zig");
const Texture = @import("Texture.zig");
const three = @import("../three/__root__.zig");
const shaders = @import("../shaders/__root__.zig");
const RgbaImage = @import("../image.zig").RgbaImage;
const zigstd = @import("../../zigstd.zig");

const Allocator = zigstd.Allocator;
const TriangleVertex = rglvk.TriangleVertex;
const Triangles = @This();

/// By `three.Cull`, then depth test and write; made on first use.
pipelines: [3][2][2]?gpu.Pipeline = @splat(@splat(@splat(null))),
/// The render pass `pipelines` were made for.
render_pass: vk.RenderPass = .null,
/// By `three.Filter` and `three.Wrap`; made on first use.
samplers: [2][2]vk.Sampler = @splat(@splat(.null)),
white: ?Texture = null,
vertices: gpu.InstanceBuffer = .{},
/// This frame's textures, one per distinct image, and a set per run.
images: std.ArrayList(Image) = .empty,
sets: std.ArrayList(vk.DescriptorSet) = .empty,
pool: vk.DescriptorPool = .null,

const Image = struct { source: *const RgbaImage, tex: Texture };

fn vertexAttr(location: u32, format: vk.Format, offset: u32) vk.VertexInputAttributeDescription {
    return .{ .binding = 0, .location = location, .format = format, .offset = offset };
}

pub const attrs = [_]vk.VertexInputAttributeDescription{
    vertexAttr(0, .r32g32b32a32_sfloat, @offsetOf(TriangleVertex, "pos")),
    vertexAttr(1, .r32g32b32a32_sfloat, @offsetOf(TriangleVertex, "color")),
    vertexAttr(2, .r32g32_sfloat, @offsetOf(TriangleVertex, "uv")),
};

/// Makes the pipelines, textures and sets `surface`'s runs need and uploads
/// its vertices, outside a render pass. `release` the last frame's first.
pub fn prepare(d: *Triangles, gpa: Allocator, ctx: Texture.Context, render_pass: vk.RenderPass, surface: *const rglvk.VkSurface) !void {
    const dev = ctx.dev;
    zigstd.assert(d.images.items.len == 0 and d.sets.items.len == 0);
    const draws = surface.triangle_draws.items;
    if (draws.len == 0) return;
    if (d.render_pass != render_pass) {
        d.destroyPipelines(dev);
        d.render_pass = render_pass;
    }
    if (d.white == null) d.white = try Texture.create(ctx, .r8g8b8a8_unorm, 1, 1, &.{ 255, 255, 255, 255 });
    errdefer d.release(dev);
    d.pool = try Texture.descriptorPool(dev, @intCast(draws.len));
    try d.sets.ensureTotalCapacity(gpa, draws.len);
    for (draws) |draw| {
        const pl = try d.pipeline(dev, draw.options);
        const tex = if (draw.options.texture) |img| try d.texture(gpa, ctx, img) else d.white.?;
        d.sets.appendAssumeCapacity(try tex.descriptorSet(dev, d.pool, pl, try d.sampler(dev, draw.options.sampler)));
    }
    try d.vertices.upload(dev, ctx.mem_props, std.mem.sliceAsBytes(surface.vertices.items));
}

/// Records `surface`'s runs in draw order, inside an active render pass
/// whose viewport (depth 0 to 1) and scissor the caller set.
pub fn record(d: *const Triangles, dev: vk.DeviceProxy, cmd: vk.CommandBuffer, surface: *const rglvk.VkSurface) void {
    const draws = surface.triangle_draws.items;
    if (draws.len == 0) return;
    const offsets = [_]vk.DeviceSize{0};
    dev.cmdBindVertexBuffers(cmd, 0, (&d.vertices.buf)[0..1], &offsets);
    var bound: vk.Pipeline = .null;
    for (draws, d.sets.items) |draw, set| {
        const p = d.slot(draw.options).*.?;
        if (p.handle != bound) {
            dev.cmdBindPipeline(cmd, .graphics, p.handle);
            bound = p.handle;
        }
        dev.cmdBindDescriptorSets(cmd, .graphics, p.layout, 0, (&set)[0..1], null);
        dev.cmdDraw(cmd, draw.count, 1, draw.first, 0);
    }
}

/// Frees this frame's textures and sets, once the GPU is done with them.
pub fn release(d: *Triangles, dev: vk.DeviceProxy) void {
    for (d.images.items) |im| im.tex.deinit(dev);
    d.images.clearRetainingCapacity();
    d.sets.clearRetainingCapacity();
    if (d.pool != .null) dev.destroyDescriptorPool(d.pool, null);
    d.pool = .null;
}

pub fn deinit(d: *Triangles, gpa: Allocator, dev: vk.DeviceProxy) void {
    d.release(dev);
    d.images.deinit(gpa);
    d.sets.deinit(gpa);
    d.destroyPipelines(dev);
    for (&d.samplers) |*row| for (row) |s| {
        if (s != .null) dev.destroySampler(s, null);
    };
    if (d.white) |t| t.deinit(dev);
    d.vertices.deinit(dev);
    d.* = .{};
}

fn destroyPipelines(d: *Triangles, dev: vk.DeviceProxy) void {
    for (&d.pipelines) |*by_test| for (by_test) |*by_write| for (by_write) |*p| {
        if (p.*) |pl| pl.deinit(dev);
        p.* = null;
    };
}

fn slot(d: anytype, o: three.Options) @TypeOf(&d.pipelines[0][0][0]) {
    return &d.pipelines[@backingInt(o.cull)][@intFromBool(o.depth_test)][@intFromBool(o.depth_write)];
}

/// The pipeline for `o`'s culling and depth. sw's depth write without its
/// test writes every fragment, so that is an always-passing test here, as
/// Vulkan writes depth only under a test.
fn pipeline(d: *Triangles, dev: vk.DeviceProxy, o: three.Options) !gpu.Pipeline {
    const s = d.slot(o);
    if (s.*) |p| return p;
    const depth: ?gpu.PipelineOptions.Depth = if (o.depth_test or o.depth_write)
        .{ .compare = if (o.depth_test) .less else .always, .write = o.depth_write }
    else
        null;
    s.* = try gpu.createPipelineWith(dev, d.render_pass, shaders.triangles_vert, shaders.triangles_frag, &attrs, @sizeOf(TriangleVertex), true, .{
        .input_rate = .vertex,
        .topology = .triangle_list,
        .cull = switch (o.cull) {
            .none => .{},
            .back => .{ .back = true },
            .front => .{ .front = true },
        },
        // counterclockwise as seen is negative area in y-down pixels, which
        // Vulkan's area formula counts as counterclockwise
        .front_face = .counter_clockwise,
        .depth = depth,
    });
    return s.*.?;
}

fn sampler(d: *Triangles, dev: vk.DeviceProxy, s: three.Sampler) !vk.Sampler {
    const at = &d.samplers[@backingInt(s.filter)][@backingInt(s.wrap)];
    if (at.* == .null) at.* = try Texture.sampler(dev, switch (s.filter) {
        .nearest => .nearest,
        .bilinear => .linear,
    }, switch (s.wrap) {
        .repeat => .repeat,
        .clamp => .clamp_to_edge,
    });
    return at.*;
}

/// `img`'s texture this frame, uploaded on its first use.
fn texture(d: *Triangles, gpa: Allocator, ctx: Texture.Context, img: *const RgbaImage) !Texture {
    for (d.images.items) |im| if (im.source == img) return im.tex;
    try d.images.ensureUnusedCapacity(gpa, 1);
    const tex = try Texture.create(ctx, .r8g8b8a8_unorm, img.width, img.height, std.mem.sliceAsBytes(img.data));
    d.images.appendAssumeCapacity(.{ .source = img, .tex = tex });
    return tex;
}
