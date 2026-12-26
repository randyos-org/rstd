//! Drawing triangles into an image (#817): `raster.zig`'s fragments, depth
//! tested and written against an optional depth buffer, colored by their
//! vertices and an optional texture, and blended onto the pixels.

const raster = @import("raster.zig");
const sample = @import("sample.zig");
const draw = @import("../draw.zig");
const RgbaImage = @import("../image.zig").RgbaImage;
const RGBA = @import("../color/__root__.zig").RGBA;
const vector = @import("../../math/linalg/__root__.zig").vector;

const V4f32 = vector.V4f32;
const Vertex = raster.Vertex;

pub const Options = struct {
    /// Draw only where nearer than the depth buffer holds (no buffer, no test).
    depth_test: bool = true,
    depth_write: bool = true,
    cull: raster.Cull = .back,
    /// Multiplies the vertices' colors.
    texture: ?*const RgbaImage = null,
    sampler: sample.Sampler = .{},
};

pub const Error = error{IncompleteTriangle};

/// Each three of `vertices` a triangle onto `target`; `depth`, if given,
/// one per pixel of `target`. `IncompleteTriangle` if `vertices` is no
/// multiple of three.
pub fn drawTriangles(target: *RgbaImage, depth: ?[]f32, vertices: []const Vertex, options: Options) Error!void {
    if (vertices.len % 3 != 0) return error.IncompleteTriangle;
    const sink: Sink = .{ .target = target, .depth = depth, .options = options };
    var i: usize = 0;
    while (i < vertices.len) : (i += 3) {
        raster.rasterize(vertices[i..][0..3].*, options.cull, target.width, target.height, &sink);
    }
}

const Sink = struct {
    target: *RgbaImage,
    depth: ?[]f32,
    options: Options,

    pub fn fragment(s: *const Sink, f: raster.Fragment) void {
        const at = @as(usize, f.y) * s.target.width + f.x;
        if (s.depth) |d| {
            if (s.options.depth_test and !(f.depth < d[at])) return;
            if (s.options.depth_write) d[at] = f.depth;
        }
        var c = f.color;
        if (s.options.texture) |t| c *= sample.sample(t, f.uv, s.options.sampler);
        draw.blendPixel(s.target, .{ .x = f.x, .y = f.y }, toRgba(c));
    }
};

fn toRgba(c: V4f32) RGBA {
    const b = @min(@max(c, @as(V4f32, @splat(0))), @as(V4f32, @splat(1))) * @as(V4f32, @splat(255));
    return .{ .r = @intFromFloat(@round(b[0])), .g = @intFromFloat(@round(b[1])), .b = @intFromFloat(@round(b[2])), .a = @intFromFloat(@round(b[3])) };
}
