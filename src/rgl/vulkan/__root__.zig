//! Vulkan backend: batches draw calls into per-pipeline instance data. It
//! never imports the vulkan-zig bindings, so any rstd consumer can compile it.
//!
//! A `Batch` knows only its instance size (`stride`), so a custom pipeline
//! (rgui's `ui.zig`) batches through `drawCustom` under its own `PipelineId`.
//! rgl.zig's SDF shape pipeline is the fallback for every box and line shape.
//!
//! `endFrame` is a no-op: the device owner (`gpu.zig`, behind `-Dvulkan`)
//! uploads and records the batches, then calls `clearBatches`.

const std = @import("std");
const geometry = @import("../geometry.zig");
const Point = geometry.Point;
const PointF32 = geometry.PointF32;
const Rect = geometry.Rect;
const color = @import("../color/__root__.zig");
const RGBA = color.RGBA;
const RgbaImage = @import("../image.zig").RgbaImage;
const vga_font = @import("../font/vga/__root__.zig");
const layout = @import("../shaders/layout.zig");
const rect_inst = @import("../rect.zig");
const three = @import("../three/__root__.zig");
const srgb8 = @import("../color/srgb8.zig");
const zigstd = @import("../../zigstd.zig");
const Allocator = zigstd.Allocator;

/// Real vk-zig-backed pipeline/command-buffer code, kept in its own file so
/// it (and its `@import("vulkan")`) is only ever analyzed by a consumer
/// that actually references it; see gpu.zig's own header.
pub const gpu = @import("gpu.zig");
/// The VGA glyph atlas `drawText` lays text out on; no Vulkan.
pub const atlas = @import("atlas.zig");
/// What each image of a swap chain shows (#506); no Vulkan.
pub const ImageAges = @import("ImageAges.zig");
/// Which failures of a window's presenter may pass with time (N518); no Vulkan.
pub const failure = @import("failure.zig");

pub const ShapeKind = layout.ShapeKind;
pub const RectInstance = layout.RectInstance;
pub const GlyphInstance = layout.GlyphInstance;
pub const ImageInstance = layout.ImageInstance;
pub const TriangleVertex = layout.TriangleVertex;

/// A run of `drawTriangles`' vertices drawn with one `options` (`gpu.Triangles`).
pub const TriangleDraw = struct {
    first: u32,
    count: u32,
    options: three.Options,
};

/// Unlike rect/glyph (which share one atlas or no texture at all), the
/// image pipeline binds one texture per draw; so instances have to stay
/// grouped by source `RgbaImage` for batching (same image -> one draw call
/// with N instances) to mean anything. Kept as its own field rather than
/// going through the generic `Batch` map for exactly that reason.
pub const ImageDraw = struct {
    image: *const RgbaImage,
    instance: ImageInstance,
};

/// Identifies which pipeline a batch of instances belongs to. rgl reserves
/// a handful of low values for its own built-in pipelines; anything else
/// (>= `custom_pipeline_id_start`) is free for an app or a custom shader
/// to claim via `drawCustom`; there's no registration step here, since
/// `Batch` is created on first use and doesn't need to know anything about
/// the pipeline beyond its instance stride.
pub const PipelineId = u32;
pub const rect_pipeline_id: PipelineId = 0;
pub const glyph_pipeline_id: PipelineId = 1;
pub const image_pipeline_id: PipelineId = 2;
pub const custom_pipeline_id_start: PipelineId = 16;

/// Raw accumulated instance data for one pipeline: `stride` apart, however
/// many bytes long. Never knows the concrete instance struct; that's
/// what lets a custom shader's instances batch exactly like a built-in
/// one's, and lets gpu.zig upload/draw any of them with one function.
pub const Batch = struct {
    stride: usize = 0,
    bytes: std.ArrayList(u8) = .empty,

    pub fn count(self: Batch) usize {
        if (self.stride == 0) return 0;
        return self.bytes.items.len / self.stride;
    }

    fn append(self: *Batch, alloc: Allocator, comptime T: type, instance: T) !void {
        zigstd.assert(self.stride == 0 or self.stride == @sizeOf(T));
        self.stride = @sizeOf(T);
        try self.bytes.appendSlice(alloc, std.mem.asBytes(&instance));
    }

    /// Reinterprets the accumulated bytes as `[]const T`; `T` must be the
    /// same type (or at least the same size) every caller of `append` used.
    pub fn items(self: Batch, comptime T: type) []const T {
        zigstd.assert(@sizeOf(T) == self.stride);
        const ptr: [*]const T = @ptrCast(@alignCast(self.bytes.items.ptr));
        return ptr[0..self.count()];
    }

    fn clear(self: *Batch) void {
        self.bytes.clearRetainingCapacity();
    }

    fn deinit(self: *Batch, alloc: Allocator) void {
        self.bytes.deinit(alloc);
    }
};

const BatchEntry = struct { id: PipelineId, batch: Batch };

pub const InitOptions = struct {};

pub const VkSurface = struct {
    const Self = @This();

    alloc: Allocator,
    clear_color: ?RGBA = null,
    /// Small in practice (rect/glyph/image plus however many custom
    /// pipelines an app registers, not per-frame growth), so a linear
    /// scan beats pulling in a hash map for this.
    batches: std.ArrayList(BatchEntry) = .empty,
    images: std.ArrayList(ImageDraw) = .empty,
    /// `drawTriangles`' vertices, in draw order, and their runs.
    vertices: std.ArrayList(TriangleVertex) = .empty,
    triangle_draws: std.ArrayList(TriangleDraw) = .empty,
    /// `drawRects`' instances, in draw order, and the ops that draw them.
    rects: std.ArrayList(RectInst) = .empty,
    ops: std.ArrayList(Op) = .empty,

    pub fn init(alloc: Allocator, width: u32, height: u32, options: InitOptions) !Self {
        _ = width;
        _ = height;
        _ = options;
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *Self, alloc: Allocator) void {
        for (self.batches.items) |*entry| entry.batch.deinit(alloc);
        self.batches.deinit(alloc);
        self.images.deinit(alloc);
        self.vertices.deinit(alloc);
        self.triangle_draws.deinit(alloc);
        self.rects.deinit(alloc);
        self.ops.deinit(alloc);
    }

    fn batchFor(self: *Self, id: PipelineId) !*Batch {
        for (self.batches.items) |*entry| {
            if (entry.id == id) return &entry.batch;
        }
        try self.batches.append(self.alloc, .{ .id = id, .batch = .{} });
        return &self.batches.items[self.batches.items.len - 1].batch;
    }

    fn appendInstance(self: *Self, id: PipelineId, comptime T: type, instance: T) !void {
        const b = try self.batchFor(id);
        try b.append(self.alloc, T, instance);
    }

    /// Read-only lookup for gpu.zig (or any other consumer) to record a
    /// pipeline's batch; `null` if nothing's ever been drawn with `id`.
    pub fn batch(self: *const Self, id: PipelineId) ?*const Batch {
        for (self.batches.items) |*entry| {
            if (entry.id == id) return &entry.batch;
        }
        return null;
    }
};

fn rgbaToVec4(c: RGBA) [4]f32 {
    const f = c.toRGBAf32();
    return .{ f.r, f.g, f.b, f.a };
}

pub fn beginFrame(surface: *VkSurface, clear: ?RGBA) void {
    surface.clear_color = clear;
}

/// No GPU work happens here; see this file's header.
pub fn endFrame(surface: *VkSurface) void {
    _ = surface;
}

/// Called by whoever just uploaded+recorded this frame's batches (gpu.zig),
/// once it's safe to reuse them for the next frame.
pub fn clearBatches(surface: *VkSurface) void {
    for (surface.batches.items) |*entry| entry.batch.clear();
    surface.images.clearRetainingCapacity();
    surface.vertices.clearRetainingCapacity();
    surface.triangle_draws.clearRetainingCapacity();
    surface.rects.clearRetainingCapacity();
    surface.ops.clearRetainingCapacity();
}

/// Each three of `vertices` a triangle in clip space, as `three.drawTriangles`
/// draws them; recorded for `gpu.Triangles`, which tests and writes depth
/// only where the caller's render pass has a depth attachment.
/// `IncompleteTriangle` if `vertices` is no multiple of three.
pub fn drawTriangles(surface: *VkSurface, vertices: []const three.Vertex, options: three.Options) (Allocator.Error || three.Error)!void {
    if (vertices.len % 3 != 0) return error.IncompleteTriangle;
    if (vertices.len == 0) return;
    try surface.triangle_draws.ensureUnusedCapacity(surface.alloc, 1);
    try surface.vertices.ensureUnusedCapacity(surface.alloc, vertices.len);
    const first: u32 = @intCast(surface.vertices.items.len);
    for (vertices) |v| surface.vertices.appendAssumeCapacity(.{ .pos = v.pos, .color = v.color, .uv = v.uv });
    const count: u32 = @intCast(vertices.len);
    const draws = surface.triangle_draws.items;
    if (draws.len > 0 and std.meta.eql(draws[draws.len - 1].options, options)) {
        draws[draws.len - 1].count += count;
    } else surface.triangle_draws.appendAssumeCapacity(.{ .first = first, .count = count, .options = options });
}

/// A run of `drawRects`' instances (`rects`, from `first`) drawn with one
/// group's texture, transform, clip and transparency (`gpu.Rects`).
pub const RectOp = struct {
    group: rect_inst.Group,
    first: u32,
    count: u32,
};

/// A blur of what is under `area` (`rgl.blur`), in order (`gpu.Blur`).
pub const BlurOp = struct {
    area: rect_inst.Bounds,
    clip: ?rect_inst.Bounds,
    blur_size: f32,
    corner_radii: [4]f32,
};

/// What the device draws, in order: `gpu.Renderer` records each.
pub const Op = union(enum) {
    rects: RectOp,
    blur: BlurOp,
};

/// The blur pipeline's push constants on the host (shaders/layout.zig).
pub const BlurGlobals = layout.BlurGlobals([2]f32, [4]f32);

/// Records a blur of `area` within `clip` and inside its corners of
/// `corner_radii`, as `blur.blurPixels` blurs on the software surface.
pub fn blur(surface: *VkSurface, area: rect_inst.Bounds, clip: ?rect_inst.Bounds, blur_size: f32, corner_radii: [4]f32) Allocator.Error!void {
    try surface.ops.append(surface.alloc, .{ .blur = .{ .area = area, .clip = clip, .blur_size = blur_size, .corner_radii = corner_radii } });
}

/// The rect pipeline's push constants on the host (shaders/layout.zig).
pub const RectGlobals = layout.RectGlobals([2]f32, [4]f32);
pub const RectInst = layout.RectInst;

/// `drawRects`' instances in the rect pipeline's form; one group of them
/// is drawn as one op, consecutive groups alike as one. The group's
/// texture must live until the frame is recorded.
pub fn drawRects(surface: *VkSurface, group: rect_inst.Group, instances: []const rect_inst.Instance) Allocator.Error!void {
    if (instances.len == 0) return;
    try surface.ops.ensureUnusedCapacity(surface.alloc, 1);
    try surface.rects.ensureUnusedCapacity(surface.alloc, instances.len);
    const first: u32 = @intCast(surface.rects.items.len);
    for (instances) |inst| surface.rects.appendAssumeCapacity(rectInst(inst));
    const count: u32 = @intCast(instances.len);
    const ops = surface.ops.items;
    if (ops.len > 0) switch (ops[ops.len - 1]) {
        .rects => |*last| if (last.first + last.count == first and std.meta.eql(last.group, group)) {
            last.count += count;
            return;
        },
        .blur => {},
    };
    surface.ops.appendAssumeCapacity(.{ .rects = .{ .group = group, .first = first, .count = count } });
}

fn rectInst(inst: rect_inst.Instance) RectInst {
    var colors: [4][4]f32 = undefined;
    for (&colors, inst.colors) |*d, c| d.* = c.toArray();
    return .{
        .dst = .{ inst.dst.min.x, inst.dst.min.y, inst.dst.max.x, inst.dst.max.y },
        .src = .{ inst.src.min.x, inst.src.min.y, inst.src.max.x, inst.src.max.y },
        .colors = colors,
        .radii = inst.corner_radii,
        .style = .{ inst.border_thickness, inst.edge_softness, if (inst.omit_texture) 1 else 0, inst.shear },
    };
}

/// `group`'s push constants on a `width` by `height` canvas, its texture
/// `texture_size`; null when its transform cannot be inverted, where the
/// software surface draws nothing.
pub fn rectGlobals(group: rect_inst.Group, width: u32, height: u32, texture_size: [2]f32) ?RectGlobals {
    const m = group.xform;
    const det = m[0][0] * m[1][1] - m[0][1] * m[1][0];
    if (det == 0 or !std.math.isFinite(det)) return null;
    return .{
        .viewport = .{ @floatFromInt(width), @floatFromInt(height) },
        .texture_size = texture_size,
        .xform_x = .{ m[0][0], m[0][1], m[0][2], 0 },
        .xform_y = .{ m[1][0], m[1][1], m[1][2], 0 },
        .scale = .{ @sqrt(m[0][0] * m[0][0] + m[1][0] * m[1][0]), @sqrt(m[0][1] * m[0][1] + m[1][1] * m[1][1]) },
        .opacity = 1 - group.transparency,
        .textured = @intFromBool(group.texture != null),
    };
}

/// The scissor for `clip` on a `width` by `height` canvas: its corners cut
/// to whole pixels, as `rect.pixelBox` cuts them; null when it holds none.
pub fn clipBox(clip: ?rect_inst.Bounds, width: u32, height: u32) ?rect_inst.PixelBox {
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const c = clip orelse return if (width > 0 and height > 0) .{ .x0 = 0, .y0 = 0, .x1 = width, .y1 = height } else null;
    const x0 = @max(@trunc(c.min.x), 0);
    const y0 = @max(@trunc(c.min.y), 0);
    const x1 = @min(@trunc(c.max.x), w);
    const y1 = @min(@trunc(c.max.y), h);
    // also false for a NaN
    if (!(x0 < x1 and y0 < y1)) return null;
    return .{ .x0 = @intFromFloat(x0), .y0 = @intFromFloat(y0), .x1 = @intFromFloat(x1), .y1 = @intFromFloat(y1) };
}

/// The clear color in linear light for an sRGB canvas; null keeps what the
/// canvas holds, as a software surface keeps its pixels.
pub fn clearValue(c: ?RGBA) ?[4]f32 {
    const v = c orelse return null;
    return .{ srgb8.decode(v.r), srgb8.decode(v.g), srgb8.decode(v.b), @as(f32, @floatFromInt(v.a)) / 255 };
}

/// Batches one instance of an app- or custom-shader-owned pipeline, using
/// whatever instance struct that shader's own vertex attributes expect.
/// `pipeline` should be >= `custom_pipeline_id_start` to avoid colliding
/// with rgl's own built-in pipelines.
pub fn drawCustom(surface: *VkSurface, pipeline: PipelineId, comptime Instance: type, instance: Instance) !void {
    zigstd.assert(pipeline >= custom_pipeline_id_start);
    try surface.appendInstance(pipeline, Instance, instance);
}

pub fn drawLine(surface: *VkSurface, p0: PointF32, p1: PointF32, width: f32, c: RGBA) !void {
    const d = p1.sub(p0);
    const length = d.length();
    const mid = p0.add(p1).scaled(0.5);
    // A zero-length line degenerates to a dot: draw it as a small square
    // rather than a zero-area rect that'd rasterize to nothing.
    const size: PointF32 = if (length == 0) .{ .x = width, .y = width } else .{ .x = length, .y = width };
    const rotation: f32 = if (length == 0) 0 else std.math.atan2(d.y, d.x);
    try surface.appendInstance(rect_pipeline_id, RectInstance, .{
        .rect_pos = .{ mid.x - size.x / 2, mid.y - size.y / 2 },
        .rect_size = .{ size.x, size.y },
        .rotation = rotation,
        .fill_color = rgbaToVec4(c),
    });
}

fn rectInstance(rect: Rect, c: RGBA) RectInstance {
    return .{
        .rect_pos = .{ @floatFromInt(rect.x), @floatFromInt(rect.y) },
        .rect_size = .{ @floatFromInt(rect.w), @floatFromInt(rect.h) },
        .fill_color = rgbaToVec4(c),
    };
}

pub fn fillRect(surface: *VkSurface, rect: Rect, c: RGBA) !void {
    try surface.appendInstance(rect_pipeline_id, RectInstance, rectInstance(rect, c));
}

pub fn strokeRect(surface: *VkSurface, rect: Rect, width: f32, c: RGBA) !void {
    var inst = rectInstance(rect, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    inst.border_width = width;
    inst.border_color = rgbaToVec4(c);
    try surface.appendInstance(rect_pipeline_id, RectInstance, inst);
}

pub fn fillRoundRect(surface: *VkSurface, rect: Rect, radius: f32, c: RGBA) !void {
    var inst = rectInstance(rect, c);
    inst.corner_radius = radius;
    try surface.appendInstance(rect_pipeline_id, RectInstance, inst);
}

pub fn fillCircle(surface: *VkSurface, center: PointF32, radius: f32, c: RGBA) !void {
    try surface.appendInstance(rect_pipeline_id, RectInstance, .{
        .rect_pos = .{ center.x - radius, center.y - radius },
        .rect_size = .{ radius * 2, radius * 2 },
        .fill_color = rgbaToVec4(c),
        .shape_kind = @backingInt(ShapeKind.circle),
    });
}

/// Lays out `text` on the embedded 8x16 VGA font's grid. No atlas texture
/// exists yet to actually sample from (see gpu.zig); this only records
/// where each glyph would sit in a future one-row, 256-glyph-wide strip of
/// that font, atlas_pos.x = code_point * glyph_width.
pub fn drawText(surface: *VkSurface, pos: Point, text: []const u8, c: RGBA) !void {
    const glyph_w: f32 = @floatFromInt(vga_font.width);
    const glyph_h: f32 = @floatFromInt(vga_font.height);
    var pen_x: f32 = @floatFromInt(pos.x);
    const pen_y: f32 = @floatFromInt(pos.y);
    const rgba = rgbaToVec4(c);
    for (text) |ch| {
        try surface.appendInstance(glyph_pipeline_id, GlyphInstance, .{
            .glyph_pos = .{ pen_x, pen_y },
            .glyph_size = .{ glyph_w, glyph_h },
            .atlas_pos = .{ @as(f32, @floatFromInt(ch)) * glyph_w, 0 },
            .color = rgba,
        });
        pen_x += glyph_w;
    }
}

pub fn drawImage(surface: *VkSurface, pos: Point, img: *const RgbaImage) !void {
    try surface.images.append(surface.alloc, .{
        .image = img,
        .instance = .{
            .rect_pos = .{ @floatFromInt(pos.x), @floatFromInt(pos.y) },
            .rect_size = .{ @floatFromInt(img.width), @floatFromInt(img.height) },
            .color = .{ 1, 1, 1, 1 },
        },
    });
}

test "drawLine appends a rotated thin rect instance" {
    const alloc = zigstd.testAllocator;
    var surface = try VkSurface.init(alloc, 10, 10, .{});
    defer surface.deinit(alloc);

    try drawLine(&surface, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, 2, .{ .r = 255, .g = 0, .b = 0, .a = 255 });
    const rects = surface.batch(rect_pipeline_id).?;
    try zigstd.testExpectEqual(@as(usize, 1), rects.count());
    const inst = rects.items(RectInstance)[0];
    try zigstd.testExpectEqual(@as(f32, 0), inst.rotation);
    try zigstd.testExpectEqual([2]f32{ 10, 2 }, inst.rect_size);
}

test "fillRect/strokeRect/fillCircle/drawText/drawImage batch without touching a GPU" {
    const alloc = zigstd.testAllocator;
    var surface = try VkSurface.init(alloc, 10, 10, .{});
    defer surface.deinit(alloc);

    try fillRect(&surface, .{ .x = 0, .y = 0, .w = 5, .h = 5 }, .{ .r = 1, .g = 2, .b = 3, .a = 255 });
    try strokeRect(&surface, .{ .x = 0, .y = 0, .w = 5, .h = 5 }, 1, .{ .r = 1, .g = 2, .b = 3, .a = 255 });
    try fillCircle(&surface, .{ .x = 5, .y = 5 }, 3, .{ .r = 1, .g = 2, .b = 3, .a = 255 });
    try zigstd.testExpectEqual(@as(usize, 3), surface.batch(rect_pipeline_id).?.count());

    try drawText(&surface, .{ .x = 0, .y = 0 }, "hi", .{ .r = 255, .g = 255, .b = 255, .a = 255 });
    try zigstd.testExpectEqual(@as(usize, 2), surface.batch(glyph_pipeline_id).?.count());

    var img = try RgbaImage.init(alloc, 2, 2, color.RGBA.blank);
    defer img.deinit(alloc);
    try drawImage(&surface, .{ .x = 0, .y = 0 }, &img);
    try zigstd.testExpectEqual(@as(usize, 1), surface.images.items.len);

    clearBatches(&surface);
    try zigstd.testExpectEqual(@as(usize, 0), surface.batch(rect_pipeline_id).?.count());
    try zigstd.testExpectEqual(@as(usize, 0), surface.batch(glyph_pipeline_id).?.count());
    try zigstd.testExpectEqual(@as(usize, 0), surface.images.items.len);
}

test "drawCustom batches a caller-defined instance struct under its own pipeline id" {
    const alloc = zigstd.testAllocator;
    var surface = try VkSurface.init(alloc, 10, 10, .{});
    defer surface.deinit(alloc);

    const MyInstance = extern struct { pos: [2]f32, radius: f32 };
    const my_pipeline: PipelineId = custom_pipeline_id_start;

    try drawCustom(&surface, my_pipeline, MyInstance, .{ .pos = .{ 1, 2 }, .radius = 3 });
    try drawCustom(&surface, my_pipeline, MyInstance, .{ .pos = .{ 4, 5 }, .radius = 6 });

    const custom = surface.batch(my_pipeline).?;
    try zigstd.testExpectEqual(@as(usize, 2), custom.count());
    try zigstd.testExpectEqual(@as(f32, 6), custom.items(MyInstance)[1].radius);
    // Untouched pipelines stay absent rather than springing into existence.
    try zigstd.testExpectTrue(surface.batch(rect_pipeline_id) == null);
}

test "drawTriangles records vertices and merges runs that share options" {
    const alloc = zigstd.testAllocator;
    var surface = try VkSurface.init(alloc, 10, 10, .{});
    defer surface.deinit(alloc);

    const tri = [_]three.Vertex{ .{ .pos = .{ -1, 1, 0.5, 1 } }, .{ .pos = .{ -1, -1, 0.5, 1 } }, .{ .pos = .{ 1, -1, 0.5, 1 }, .uv = .{ 1, 0 } } };
    try drawTriangles(&surface, &tri, .{});
    try drawTriangles(&surface, &tri, .{});
    try drawTriangles(&surface, &tri, .{ .cull = .none });
    try zigstd.testExpectError(error.IncompleteTriangle, drawTriangles(&surface, tri[0..2], .{}));
    try zigstd.testExpectEqual(@as(usize, 9), surface.vertices.items.len);
    try zigstd.testExpectEqual([2]f32{ 1, 0 }, surface.vertices.items[5].uv);
    const draws = surface.triangle_draws.items;
    try zigstd.testExpectEqual(@as(usize, 2), draws.len);
    try zigstd.testExpectEqual(@as(u32, 6), draws[0].count);
    try zigstd.testExpectEqual(@as(u32, 6), draws[1].first);

    clearBatches(&surface);
    try zigstd.testExpectEqual(@as(usize, 0), surface.triangle_draws.items.len);
}

test {
    _ = @import("_test/rects.zig");
    _ = @import("_test/ages.zig");
    _ = @import("_test/failure.zig");
}
