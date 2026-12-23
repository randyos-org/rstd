//! rgl's rectangle instances (`rgl.rect`, N258, textures N344, blurs N345) on the device, checked
//! against the software surface, which is their reference: each case drawn
//! by `rect.drawPixels` and by `gpu.Renderer` on a canvas, then compared
//! pixel by pixel. A channel may differ by `tolerance`: the GPU encodes
//! sRGB in hardware and decodes texels by a power where the software path
//! uses tables, and orders its float operations its own way. A pixel whose
//! center falls exactly on a hard edge may go either way: up to `ties` of
//! them a case may differ by more.

const std = @import("std");
const vk = @import("vulkan");
const rstd = @import("rstd");
const Headless = @import("Headless.zig");

const rgl = rstd.rgl;
const gpu = rgl.vulkan.gpu;
const rect = rgl.rect;
const RGBA = rgl.color.RGBA;
const RGBAf32 = rgl.color.RGBAf32;
const RgbaImage = rgl.RgbaImage;
const Allocator = std.mem.Allocator;

const width = 128;
const height = 96;
/// The most a channel may differ by, in 255ths.
pub const tolerance = 1;
/// The most pixels of a case that may differ by more.
pub const ties = 2;

fn rgba(r: f32, g: f32, b: f32, a: f32) RGBAf32 {
    return .{ .r = r, .g = g, .b = b, .a = a };
}

fn box(x0: f32, y0: f32, x1: f32, y1: f32) rect.Bounds {
    return .{ .min = .{ .x = x0, .y = y0 }, .max = .{ .x = x1, .y = y1 } };
}

fn solid(c: RGBAf32) [4]RGBAf32 {
    return @splat(c);
}

const red = rgba(0.9, 0.1, 0.05, 1);
const blue = rgba(0.05, 0.2, 0.8, 1);
const glass = rgba(0.2, 0.9, 0.4, 0.45);
const white = rgba(1, 1, 1, 1);

/// One draw on a background: a group and its instances.
pub const Case = struct {
    name: []const u8,
    background: RGBA = .{ .r = 16, .g = 32, .b = 48, .a = 255 },
    group: rect.Group = .{},
    /// Draws with `pattern`, so filtered.
    texture: ?rgl.three.Filter = null,
    instances: []const rect.Instance,
    /// Drawn after the instances, in order.
    blurs: []const Blurred = &.{},
    /// Drawn after the blurs, in the group.
    after: []const rect.Instance = &.{},
};

/// A blur after the instances, as `blur.blurPixels` takes it.
pub const Blurred = struct {
    area: rect.Bounds,
    clip: ?rect.Bounds = null,
    blur_size: f32,
    corner_radii: [4]f32 = @splat(0),
};

/// Something with edges to blur.
const busy = [_]rect.Instance{
    .{ .dst = box(0, 0, 128, 96), .colors = .{ red, blue, rgba(0.1, 0.9, 0.1, 1), rgba(1, 1, 0.2, 1) } },
    .{ .dst = box(30, 20, 34, 80), .colors = solid(white) },
    .{ .dst = box(60, 40, 110, 44), .colors = solid(rgba(0, 0, 0, 1)) },
    .{ .dst = box(4, 70, 30, 92), .colors = solid(glass), .corner_radii = @splat(6) },
};

const c30 = @cos(@as(f32, 0.5236));
const s30 = @sin(@as(f32, 0.5236));

pub const cases = [_]Case{
    .{ .name = "plain", .instances = &.{
        .{ .dst = box(4, 4, 40, 30), .colors = solid(red) },
        .{ .dst = box(44.5, 4.25, 80.75, 30.5), .colors = solid(blue) },
        .{ .dst = box(84, 4, 124, 30), .colors = solid(glass) },
        .{ .dst = box(10, 40, 120, 90), .colors = solid(rgba(1, 1, 1, 0.2)) },
    } },
    .{ .name = "corner colors", .instances = &.{
        .{ .dst = box(4, 4, 124, 92), .colors = .{ red, blue, rgba(0.1, 0.9, 0.1, 1), rgba(1, 1, 0.2, 0.3) } },
    } },
    .{ .name = "radii", .instances = &.{
        .{ .dst = box(4, 4, 60, 44), .colors = solid(red), .corner_radii = .{ 4, 8, 12, 16 } },
        .{ .dst = box(66, 4, 124, 44), .colors = solid(blue), .corner_radii = @splat(10), .edge_softness = 1 },
        .{ .dst = box(4.5, 50.5, 60.5, 92.5), .colors = solid(glass), .corner_radii = @splat(20) },
    } },
    .{ .name = "borders", .instances = &.{
        .{ .dst = box(4, 4, 60, 44), .colors = solid(red), .border_thickness = 2 },
        .{ .dst = box(66, 4, 124, 44), .colors = solid(blue), .border_thickness = 3, .corner_radii = @splat(8), .edge_softness = 1 },
        .{ .dst = box(4, 50, 124, 92), .colors = .{ red, blue, red, blue }, .border_thickness = 1, .corner_radii = .{ 0, 6, 6, 0 } },
    } },
    .{ .name = "soft", .instances = &.{
        .{ .dst = box(10, 10, 118, 86), .colors = solid(rgba(0, 0, 0, 0.6)), .corner_radii = @splat(6), .edge_softness = 8 },
        .{ .dst = box(30, 30, 90, 60), .colors = solid(rgba(1, 1, 1, 1)), .edge_softness = 0.5 },
    } },
    .{ .name = "shear", .instances = &.{
        .{ .dst = box(10, 10, 60, 40), .colors = solid(red), .shear = 20 },
        .{ .dst = box(70, 10, 120, 40), .colors = solid(blue), .shear = -6, .corner_radii = @splat(4) },
    } },
    .{ .name = "transform", .group = .{ .xform = .{ .{ 1.5 * c30, -1.5 * s30, 60 }, .{ 1.5 * s30, 1.5 * c30, 10 }, .{ 0, 0, 1 } } }, .instances = &.{
        .{ .dst = box(0, 0, 40, 24), .colors = solid(red), .corner_radii = @splat(5) },
        .{ .dst = box(10, 30, 50, 44), .colors = .{ red, blue, glass, red }, .border_thickness = 2 },
    } },
    .{ .name = "transparency", .group = .{ .transparency = 0.4 }, .instances = &.{
        .{ .dst = box(4, 4, 80, 60), .colors = solid(red) },
        .{ .dst = box(40, 30, 124, 92), .colors = solid(glass), .corner_radii = @splat(9) },
    } },
    .{ .name = "clip", .group = .{ .clip = box(20.7, 12.2, 100.9, 70.5) }, .instances = &.{
        .{ .dst = box(4, 4, 124, 92), .colors = .{ red, blue, red, blue } },
    } },
    .{ .name = "empty clip", .group = .{ .clip = box(50, 50, 40, 60) }, .instances = &.{
        .{ .dst = box(4, 4, 124, 92), .colors = solid(red) },
    } },
    .{ .name = "over transparent", .background = .blank, .instances = &.{
        .{ .dst = box(4, 4, 80, 60), .colors = solid(glass) },
        .{ .dst = box(40, 30, 124, 92), .colors = solid(rgba(0.5, 0.2, 0.9, 0.7)), .corner_radii = @splat(9), .edge_softness = 1 },
    } },
    .{ .name = "blur", .instances = &busy, .blurs = &.{
        .{ .area = box(20, 16, 100, 70), .blur_size = 12 },
    } },
    .{ .name = "blur rounded and clipped", .instances = &busy, .blurs = &.{
        .{ .area = box(10.5, 8.3, 118, 90), .clip = box(14, 10, 90.6, 80.2), .blur_size = 24, .corner_radii = .{ 4, 8, 12, 16 } },
    }, .after = &.{
        .{ .dst = box(20, 20, 70, 50), .colors = solid(glass), .corner_radii = @splat(5), .border_thickness = 1 },
    } },
    .{ .name = "blurs at the edges", .instances = &busy, .blurs = &.{
        .{ .area = box(-10, -10, 40, 40), .blur_size = 8 },
        .{ .area = box(30, 30, 140, 100), .blur_size = 5, .corner_radii = @splat(10) },
    } },
    .{ .name = "blur widest", .instances = &busy, .blurs = &.{
        .{ .area = box(8, 8, 120, 88), .blur_size = 64 },
    } },
    .{ .name = "texture nearest", .texture = .nearest, .instances = &.{
        .{ .dst = box(4, 4, 36, 36), .src = box(0, 0, 16, 16), .colors = solid(white) },
        .{ .dst = box(40.5, 4.25, 72.5, 36.25), .src = box(0, 0, 16, 16), .colors = solid(white) },
        .{ .dst = box(80, 4, 124, 36), .src = box(4, 4, 12, 12), .colors = .{ red, blue, white, glass } },
        .{ .dst = box(4.3, 44.2, 61.7, 91.9), .src = box(-8, -8, 24, 24), .colors = solid(white), .corner_radii = @splat(8) },
        .{ .dst = box(66, 44, 124, 92), .src = box(0, 0, 16, 16), .colors = solid(white), .omit_texture = true },
    } },
    .{ .name = "texture linear", .texture = .bilinear, .instances = &.{
        .{ .dst = box(4, 4, 60, 44), .src = box(0, 0, 16, 16), .colors = solid(white) },
        .{ .dst = box(66, 4, 124, 44), .src = box(2.5, 3.5, 9.5, 12.5), .colors = solid(glass), .border_thickness = 3 },
        .{ .dst = box(4, 50, 124, 92), .src = box(0, 0, 32, 8), .colors = solid(white), .edge_softness = 1, .corner_radii = @splat(6) },
    } },
    .{ .name = "glyphs", .texture = .nearest, .instances = &.{
        .{ .dst = box(10, 10, 18, 26), .src = box(0, 0, 8, 16), .colors = solid(white) },
        .{ .dst = box(18, 10, 26, 26), .src = box(8, 0, 16, 16), .colors = solid(red) },
        .{ .dst = box(26, 10, 34, 26), .src = box(0, 0, 8, 16), .colors = solid(glass) },
    } },
    .{ .name = "texture transformed", .texture = .bilinear, .group = .{ .xform = .{ .{ 1.5 * c30, -1.5 * s30, 60 }, .{ 1.5 * s30, 1.5 * c30, 10 }, .{ 0, 0, 1 } }, .transparency = 0.2 }, .instances = &.{
        .{ .dst = box(0, 0, 40, 30), .src = box(0, 0, 16, 16), .colors = solid(white), .corner_radii = @splat(4) },
    } },
};

/// A 16 by 16 texture whose colors and coverage vary from texel to texel.
fn pattern(gpa: Allocator) !RgbaImage {
    var img = try RgbaImage.init(gpa, 16, 16, .blank);
    for (0..16) |y| for (0..16) |x| {
        const v: u8 = @intCast(x * 16 + y);
        const a: u8 = if ((x + y) % 5 == 0) 0 else @intCast(64 + (x * y * 3) % 192);
        img.data[y * 16 + x] = .{ .r = v, .g = @intCast((x * 37 + y * 11) % 256), .b = 255 - v, .a = a };
    };
    return img;
}

/// What one comparison found.
pub const Result = struct {
    /// Pixels where a channel differs by more than `tolerance`.
    failures: u32 = 0,
    /// Pixels that differ at all.
    differing: u32 = 0,
    /// The largest difference in a channel.
    worst: u8 = 0,
};

/// `got` (the device's RGBA8 rows) against `want`.
pub fn compare(got: []const u8, want: RgbaImage, name: []const u8) Result {
    var r: Result = .{};
    for (want.data, 0..) |w, i| {
        const g = got[i * 4 ..][0..4];
        const diff = @max(@max(absDiff(g[0], w.r), absDiff(g[1], w.g)), @max(absDiff(g[2], w.b), absDiff(g[3], w.a)));
        if (diff == 0) continue;
        r.differing += 1;
        r.worst = @max(r.worst, diff);
        if (diff <= tolerance) continue;
        r.failures += 1;
        if (r.failures <= 8) std.debug.print("{s} ({d},{d}): got {d} {d} {d} {d}, want {d} {d} {d} {d}\n", .{ name, i % want.width, i / want.width, g[0], g[1], g[2], g[3], w.r, w.g, w.b, w.a });
    }
    return r;
}

fn absDiff(a: u8, b: u8) u8 {
    return if (a > b) a - b else b - a;
}

fn context(h: *const Headless) gpu.Texture.Context {
    return .{ .dev = h.dev, .mem_props = h.mem_props, .queue = h.queue, .pool = h.pool };
}

/// A canvas of the device with a renderer, kept from one draw to the next
/// as a window keeps them, and a buffer to read the canvas back.
pub const Device = struct {
    h: *const Headless,
    canvas: gpu.Canvas,
    renderer: gpu.Renderer,
    buf: Headless.Buffer,

    pub fn init(h: *const Headless, gpa: Allocator, w: u32, ht: u32) !Device {
        const canvas = try gpu.Canvas.init(h.dev, h.mem_props, .r8g8b8a8_srgb, w, ht);
        errdefer canvas.deinit(h.dev);
        var renderer = try gpu.Renderer.init(gpa, context(h), canvas);
        errdefer renderer.deinit(gpa, h.dev);
        const buf = try h.buffer(@as(usize, w) * ht * 4, .{ .transfer_dst = true });
        return .{ .h = h, .canvas = canvas, .renderer = renderer, .buf = buf };
    }

    pub fn deinit(d: *Device, gpa: Allocator) void {
        d.buf.deinit(d.h);
        d.renderer.deinit(gpa, d.h.dev);
        d.canvas.deinit(d.h.dev);
    }

    /// Draws `surface` on the canvas and reads it back into `out`.
    pub fn draw(d: *Device, gpa: Allocator, surface: *const rgl.vulkan.VkSurface, out: []u8) !void {
        try d.renderer.prepare(gpa, context(d.h), d.canvas, surface);
        try d.h.submit(Frame{ .d = d, .surface = surface }, Frame.record);
        @memcpy(out, try d.buf.map(d.h));
        d.buf.unmap(d.h);
    }

    const Frame = struct {
        d: *const Device,
        surface: *const rgl.vulkan.VkSurface,

        fn record(f: Frame, cmd: vk.CommandBuffer) !void {
            const d = f.d;
            try d.renderer.record(d.h.dev, cmd, d.canvas, f.surface);
            d.canvas.copyToBuffer(d.h.dev, cmd, d.buf.buf);
        }
    };
};

/// Draws `case` with `tex` both ways and compares; whether it passed.
fn check(gpa: Allocator, device: *Device, case: Case, tex: *const RgbaImage, got: []u8) !bool {
    var group = case.group;
    if (case.texture) |filter| {
        group.texture = tex;
        group.filter = filter;
    }
    var want = try RgbaImage.init(gpa, width, height, case.background);
    defer want.deinit(gpa);
    rect.drawPixels(&want, group, case.instances);
    for (case.blurs) |b| try rgl.blur.blurPixels(gpa, &want, b.area, b.clip, b.blur_size, b.corner_radii);
    rect.drawPixels(&want, group, case.after);

    var surface = try rgl.vulkan.VkSurface.init(gpa, width, height, .{});
    defer surface.deinit(gpa);
    rgl.vulkan.beginFrame(&surface, case.background);
    try rgl.vulkan.drawRects(&surface, group, case.instances);
    for (case.blurs) |b| try rgl.vulkan.blur(&surface, b.area, b.clip, b.blur_size, b.corner_radii);
    try rgl.vulkan.drawRects(&surface, group, case.after);
    try device.draw(gpa, &surface, got);

    const r = compare(got, want, case.name);
    std.debug.print("rects {s}: {d} pixels differ, by {d} at most, {d} by more than {d}\n", .{ case.name, r.differing, r.worst, r.failures, tolerance });
    return r.failures <= ties;
}

/// Each case both ways on one device, then a textured case again once its
/// texture's pixels changed (drawn from the new pixels, N344); the count of
/// cases that failed.
pub fn run(h: *Headless, gpa: Allocator) !u32 {
    var failed: u32 = 0;
    const got = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(got);
    var tex = try pattern(gpa);
    defer tex.deinit(gpa);
    var device = try Device.init(h, gpa, width, height);
    defer device.deinit(gpa);
    for (cases) |case| {
        if (!try check(gpa, &device, case, &tex, got)) failed += 1;
    }
    for (tex.data) |*p| p.* = .{ .r = p.b, .g = p.r, .b = p.g, .a = 255 -| p.a };
    var again = cases[cases.len - 4];
    again.name = "texture changed";
    if (!try check(gpa, &device, again, &tex, got)) failed += 1;
    return failed;
}
