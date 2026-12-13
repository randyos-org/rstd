//! rgl's triangle pipeline (`gpu.Triangles`, #1109) on the device, checked
//! against the software renderer: one scene of depth-tested, culled,
//! blended and textured triangles drawn through `rgl.vulkan` and `rgl.sw`,
//! then compared wherever a pixel lies inside one draw's coverage. `sw`
//! draws the scene again with a flat color per draw to tell where, as edge
//! pixels may round apart.

const std = @import("std");
const vk = @import("vulkan");
const rstd = @import("rstd");
const Headless = @import("Headless.zig");

const rgl = rstd.rgl;
const three = rgl.three;
const gpu = rgl.vulkan.gpu;
const RGBA = rgl.color.RGBA;
const RgbaImage = rgl.RgbaImage;
const Allocator = std.mem.Allocator;

const width = 64;
const height = 48;
const background: RGBA = .{ .r = 16, .g = 32, .b = 48, .a = 255 };

const white: [4]f32 = .{ 1, 1, 1, 1 };

/// A vertex at `x`, `y`, `z` after the divide by `w`.
fn at(x: f32, y: f32, z: f32, w: f32, color: [4]f32, uv: [2]f32) three.Vertex {
    return .{ .pos = .{ x * w, y * w, z * w, w }, .color = color, .uv = uv };
}

fn flat(x: f32, y: f32, z: f32, color: [4]f32) three.Vertex {
    return at(x, y, z, 1, color, .{ 0, 0 });
}

/// The left half at depth 0.8, a color in each corner.
const back = [_]three.Vertex{
    flat(-1, 1, 0.8, .{ 1, 0, 0, 1 }), flat(-1, -1, 0.8, .{ 0, 1, 0, 1 }), flat(0, -1, 0.8, .{ 0, 0, 1, 1 }),
    flat(-1, 1, 0.8, .{ 1, 0, 0, 1 }), flat(0, -1, 0.8, .{ 0, 0, 1, 1 }),  flat(0, 1, 0.8, .{ 1, 1, 0, 1 }),
};
/// In front of `back`: drawn.
const near = [_]three.Vertex{ flat(-0.8, 0.6, 0.3, white), flat(-0.8, -0.2, 0.3, white), flat(-0.2, -0.2, 0.3, white) };
/// Behind `back`: hidden.
const hidden = [_]three.Vertex{ flat(-0.5, 0.9, 0.9, .{ 1, 0, 1, 1 }), flat(-0.5, 0.1, 0.9, .{ 1, 0, 1, 1 }), flat(-0.1, 0.1, 0.9, .{ 1, 0, 1, 1 }) };
/// Clockwise as seen: culled as a back face.
const clockwise = [_]three.Vertex{ flat(-0.9, -0.4, 0.1, .{ 0, 1, 1, 1 }), flat(-0.3, -0.4, 0.1, .{ 0, 1, 1, 1 }), flat(-0.9, -0.9, 0.1, .{ 0, 1, 1, 1 }) };
/// Clockwise too, with culling off: drawn.
const unculled = [_]three.Vertex{ flat(-0.6, -0.5, 0.2, .{ 1, 0.5, 0, 1 }), flat(-0.1, -0.5, 0.2, .{ 1, 0.5, 0, 1 }), flat(-0.6, -0.95, 0.2, .{ 1, 0.5, 0, 1 }) };
/// Counterclockwise, with front faces culled: dropped.
const front = [_]three.Vertex{ flat(-0.95, 0.95, 0.05, white), flat(-0.95, 0.7, 0.05, white), flat(-0.7, 0.7, 0.05, white) };
/// Behind `back` but drawn untested and unwritten.
const untested = [_]three.Vertex{ flat(-0.3, 0.9, 0.95, .{ 0, 0.4, 0, 1 }), flat(-0.3, 0.6, 0.95, .{ 0, 0.4, 0, 1 }), flat(-0.05, 0.6, 0.95, .{ 0, 0.4, 0, 1 }) };
/// Half transparent, over `back` and under `near`.
const glass = [_]three.Vertex{ flat(-0.95, 0, 0.4, .{ 0, 0, 1, 0.5 }), flat(-0.95, -0.3, 0.4, .{ 0, 0, 1, 0.5 }), flat(-0.4, -0.3, 0.4, .{ 0, 0, 1, 0.5 }) };
/// The top right quarter, the texture repeated twice each way, tinted:
/// 4 by 3 pixels a texel, so no texel edge meets a pixel center.
const tiled = [_]three.Vertex{
    at(0, 1, 0.5, 1, .{ 1, 0.5, 1, 1 }, .{ 0, 0 }), at(0, 0, 0.5, 1, .{ 1, 0.5, 1, 1 }, .{ 0, 2 }), at(1, 0, 0.5, 1, .{ 1, 0.5, 1, 1 }, .{ 2, 2 }),
    at(0, 1, 0.5, 1, .{ 1, 0.5, 1, 1 }, .{ 0, 0 }), at(1, 0, 0.5, 1, .{ 1, 0.5, 1, 1 }, .{ 2, 2 }), at(1, 1, 0.5, 1, .{ 1, 0.5, 1, 1 }, .{ 2, 0 }),
};
/// The bottom right quarter, filtered and clamped past the texture's edges,
/// twice as far away on the right, so interpolated in perspective.
const filtered = [_]three.Vertex{
    at(0, 0, 0.5, 1, white, .{ -0.25, -0.25 }), at(0, -1, 0.5, 1, white, .{ -0.25, 1.25 }), at(1, -1, 0.5, 2, white, .{ 1.25, 1.25 }),
    at(0, 0, 0.5, 1, white, .{ -0.25, -0.25 }), at(1, -1, 0.5, 2, white, .{ 1.25, 1.25 }),  at(1, 0, 0.5, 2, white, .{ 1.25, -0.25 }),
};

const Draw = struct { verts: []const three.Vertex, options: three.Options = .{} };

fn scene(tex: *const RgbaImage) [10]Draw {
    return .{
        .{ .verts = &back },
        .{ .verts = &near },
        .{ .verts = &hidden },
        .{ .verts = &clockwise },
        .{ .verts = &unculled, .options = .{ .cull = .none } },
        .{ .verts = &front, .options = .{ .cull = .front } },
        .{ .verts = &untested, .options = .{ .depth_test = false, .depth_write = false } },
        .{ .verts = &glass, .options = .{ .depth_write = false } },
        .{ .verts = &tiled, .options = .{ .texture = tex } },
        .{ .verts = &filtered, .options = .{ .texture = tex, .sampler = .{ .filter = .bilinear, .wrap = .clamp } } },
    };
}

/// The draw whose pixels may differ most: GPUs weigh bilinear texels in a
/// few bits.
const bilinear_draw = 9;

/// A 4 by 4 texture of opaque, distinct texels.
fn testImage(gpa: Allocator) !RgbaImage {
    const img = try RgbaImage.init(gpa, 4, 4, null);
    for (0..4) |y| for (0..4) |x| {
        img.data[y * 4 + x] = .{ .r = @intCast(x * 80), .g = @intCast(y * 80), .b = @intCast(255 - (x + y) * 30), .a = 255 };
    };
    return img;
}

fn idColor(i: usize) [4]f32 {
    const f: f32 = @floatFromInt(i + 1);
    return .{ f / 16, 1 - f / 16, 0.5, 1 };
}

/// Draws the scene both ways; the count of pixels that differ.
pub fn run(h: *Headless, gpa: Allocator) !u32 {
    var tex = try testImage(gpa);
    defer tex.deinit(gpa);
    const draws = scene(&tex);

    var cpu = try rgl.sw.SwSurface.init(gpa, width, height, .{ .fill = background, .depth = true });
    defer cpu.deinit(gpa);
    for (draws) |d| try rgl.sw.drawTriangles(&cpu, d.verts, d.options);

    var ids = try rgl.sw.SwSurface.init(gpa, width, height, .{ .fill = background, .depth = true });
    defer ids.deinit(gpa);
    for (draws, 0..) |d, i| {
        var verts: [6]three.Vertex = undefined;
        for (d.verts, verts[0..d.verts.len]) |v, *f| f.* = .{ .pos = v.pos, .color = idColor(i) };
        var o = d.options;
        o.texture = null;
        try rgl.sw.drawTriangles(&ids, verts[0..d.verts.len], o);
    }

    var surface = try rgl.vulkan.VkSurface.init(gpa, width, height, .{});
    defer surface.deinit(gpa);
    for (draws) |d| try rgl.vulkan.drawTriangles(&surface, d.verts, d.options);

    const target = try Headless.Target.initWith(h, .r8g8b8a8_unorm, width, height, true);
    defer target.deinit(h);
    var tris: gpu.Triangles = .{};
    defer tris.deinit(gpa, h.dev);
    const ctx: gpu.Texture.Context = .{ .dev = h.dev, .mem_props = h.mem_props, .queue = h.queue, .pool = h.pool };
    try tris.prepare(gpa, ctx, target.render_pass, &surface);

    const out = try h.buffer(width * height * 4, .{ .transfer_dst = true });
    defer out.deinit(h);
    try h.submit(Frame{ .h = h, .target = target, .tris = &tris, .surface = &surface, .out = out }, Frame.record);
    const pixels = try out.map(h);
    defer out.unmap(h);
    return compare(pixels, cpu.target, ids.target);
}

const Frame = struct {
    h: *const Headless,
    target: Headless.Target,
    tris: *const gpu.Triangles,
    surface: *const rgl.vulkan.VkSurface,
    out: Headless.Buffer,

    fn record(f: Frame, cmd: vk.CommandBuffer) !void {
        const bg = background.toRGBAf32();
        f.target.begin(f.h, cmd, .{ bg.r, bg.g, bg.b, bg.a });
        f.tris.record(f.h.dev, cmd, f.surface);
        f.target.end(f.h, cmd, f.out);
    }
};

/// Whether `ids` is one color within a pixel of `(x, y)`.
fn interior(ids: RgbaImage, x: usize, y: usize) bool {
    if (x == 0 or y == 0 or x + 1 >= width or y + 1 >= height) return false;
    const c = ids.data[y * width + x];
    for (y - 1..y + 2) |yy| for (x - 1..x + 2) |xx| {
        if (!ids.data[yy * width + xx].equals(c)) return false;
    };
    return true;
}

/// The interior pixels where `got` (the device's, RGBA8 rows) differs from
/// `want` by more than the tolerance in a channel.
fn compare(got: []const u8, want: RgbaImage, ids: RgbaImage) u32 {
    const bilinear_id = toRgba(idColor(bilinear_draw));
    var failures: u32 = 0;
    var compared: u32 = 0;
    for (0..height) |y| for (0..width) |x| {
        if (!interior(ids, x, y)) continue;
        compared += 1;
        const tolerance: u8 = if (ids.data[y * width + x].equals(bilinear_id)) 4 else 1;
        const w = want.data[y * width + x];
        const g = got[(y * width + x) * 4 ..][0..4];
        const diff = @max(@max(absDiff(g[0], w.r), absDiff(g[1], w.g)), @max(absDiff(g[2], w.b), absDiff(g[3], w.a)));
        if (diff <= tolerance) continue;
        failures += 1;
        if (failures <= 20) std.debug.print("triangles ({d},{d}): got {d} {d} {d} {d}, want {d} {d} {d} {d}\n", .{ x, y, g[0], g[1], g[2], g[3], w.r, w.g, w.b, w.a });
    };
    std.debug.print("triangles: {d} of {d} pixels compared\n", .{ compared, width * height });
    return failures;
}

/// `c` as `sw` stores it.
fn toRgba(c: [4]f32) RGBA {
    var b: [4]u8 = undefined;
    for (&b, c) |*o, v| o.* = @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
    return .{ .r = b[0], .g = b[1], .b = b[2], .a = b[3] };
}

fn absDiff(a: u8, b: u8) u8 {
    return if (a > b) a - b else b - a;
}
