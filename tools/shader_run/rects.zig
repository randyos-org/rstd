//! rgl's rectangle instances (`rgl.rect`, N258) on the device, checked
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

/// One draw on a background: a group and its instances.
pub const Case = struct {
    name: []const u8,
    background: RGBA = .{ .r = 16, .g = 32, .b = 48, .a = 255 },
    group: rect.Group = .{},
    instances: []const rect.Instance,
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
};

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

/// Draws `surface` on a canvas of the device and reads it back into `out`.
pub fn drawOnDevice(h: *const Headless, gpa: Allocator, surface: *const rgl.vulkan.VkSurface, w: u32, ht: u32, out: []u8) !void {
    const canvas = try gpu.Canvas.init(h.dev, h.mem_props, .r8g8b8a8_srgb, w, ht);
    defer canvas.deinit(h.dev);
    const ctx: gpu.Texture.Context = .{ .dev = h.dev, .mem_props = h.mem_props, .queue = h.queue, .pool = h.pool };
    var renderer = try gpu.Renderer.init(gpa, ctx, canvas);
    defer renderer.deinit(gpa, h.dev);
    const buf = try h.buffer(@as(usize, w) * ht * 4, .{ .transfer_dst = true });
    defer buf.deinit(h);
    try renderer.prepare(gpa, ctx, surface);
    try h.submit(Frame{ .h = h, .renderer = &renderer, .canvas = canvas, .surface = surface, .out = buf }, Frame.record);
    @memcpy(out, try buf.map(h));
    buf.unmap(h);
}

const Frame = struct {
    h: *const Headless,
    renderer: *const gpu.Renderer,
    canvas: gpu.Canvas,
    surface: *const rgl.vulkan.VkSurface,
    out: Headless.Buffer,

    fn record(f: Frame, cmd: vk.CommandBuffer) !void {
        try f.renderer.record(f.h.dev, cmd, f.canvas, f.surface);
        f.canvas.copyToBuffer(f.h.dev, cmd, f.out.buf);
    }
};

/// Each case both ways; the count of cases that failed.
pub fn run(h: *Headless, gpa: Allocator) !u32 {
    var failed: u32 = 0;
    const got = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(got);
    for (cases) |case| {
        var want = try RgbaImage.init(gpa, width, height, case.background);
        defer want.deinit(gpa);
        rect.drawPixels(&want, case.group, case.instances);

        var surface = try rgl.vulkan.VkSurface.init(gpa, width, height, .{});
        defer surface.deinit(gpa);
        rgl.vulkan.beginFrame(&surface, case.background);
        try rgl.vulkan.drawRects(&surface, case.group, case.instances);
        try drawOnDevice(h, gpa, &surface, width, height, got);

        const r = compare(got, want, case.name);
        std.debug.print("rects {s}: {d} pixels differ, by {d} at most, {d} by more than {d}\n", .{ case.name, r.differing, r.worst, r.failures, tolerance });
        if (r.failures > ties) failed += 1;
    }
    return failed;
}
