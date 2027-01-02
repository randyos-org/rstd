//! Triangle rasterization for rgl's software backend (#817): clipping
//! against the near plane, backface culling, and every covered pixel with
//! its depth and perspective-correct attributes. Vertices snap to 1/256 of
//! a pixel and edges are tested exactly in integers under the top-left fill
//! rule, so triangles sharing an edge draw each of its pixels once.

const std = @import("std");
const rstd = @import("rstd");
const camera = @import("camera.zig");
const vector = rstd.math.linalg.vector;

const V2f32 = vector.V2f32;
const V3f32 = vector.V3f32;
const V4f32 = vector.V4f32;

pub const Vertex = struct {
    /// Clip space: model, view and projection applied (`camera.apply`).
    pos: V4f32,
    /// Red, green, blue and alpha in 0 to 1.
    color: V4f32 = @splat(1),
    /// Texture coordinates (`sample.sample`).
    uv: V2f32 = @splat(0),
};

/// Which faces to drop; a front face winds counterclockwise on the surface.
pub const Cull = enum { none, back, front };

/// A pixel a triangle covers, with its depth and interpolated attributes.
pub const Fragment = struct { x: u32, y: u32, depth: f32, color: V4f32, uv: V2f32 };

/// Subpixel steps per pixel.
const sub = 256;
/// Screen coordinates past this many pixels are clamped before snapping, so
/// the edge products stay in `i64`.
const limit = 1 << 20;

/// Calls `sink.fragment(f)` for each pixel of `tri` on a `width` x
/// `height` surface.
pub fn rasterize(tri: [3]Vertex, cull: Cull, width: u32, height: u32, sink: anytype) void {
    var poly: [4]Vertex = undefined;
    const n = clipNear(tri, &poly);
    if (n < 3) return;
    for (1..n - 1) |i| triangle(.{ poly[0], poly[i], poly[i + 1] }, cull, width, height, sink);
}

/// `tri` cut to its part in front of the near plane (clip z >= 0): up to
/// four vertices, in order.
fn clipNear(tri: [3]Vertex, out: *[4]Vertex) usize {
    var n: usize = 0;
    for (0..3) |i| {
        const a = tri[i];
        const b = tri[(i + 1) % 3];
        const da = a.pos[2];
        const db = b.pos[2];
        if (da >= 0) {
            out[n] = a;
            n += 1;
        }
        if ((da >= 0) != (db >= 0)) {
            out[n] = mix(a, b, da / (da - db));
            n += 1;
        }
    }
    return n;
}

fn mix(a: Vertex, b: Vertex, t: f32) Vertex {
    return .{
        .pos = a.pos + (b.pos - a.pos) * @as(V4f32, @splat(t)),
        .color = a.color + (b.color - a.color) * @as(V4f32, @splat(t)),
        .uv = a.uv + (b.uv - a.uv) * @as(V2f32, @splat(t)),
    };
}

const Fixed = [2]i64;

fn snap(v: f32) i64 {
    return @intFromFloat(@round(std.math.clamp(v, -limit, limit) * sub));
}

/// Twice the signed area of `a`, `b`, `p`: positive where `p` is to the
/// right of `a` to `b` on the surface (y down).
fn edge(a: Fixed, b: Fixed, p: Fixed) i64 {
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]);
}

/// Whether the edge `a` to `b` of a clockwise triangle is a top edge (flat,
/// going right) or a left one (going up), whose pixel centers it owns.
fn topLeft(a: Fixed, b: Fixed) bool {
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    return dy < 0 or (dy == 0 and dx > 0);
}

fn triangle(v: [3]Vertex, cull: Cull, width: u32, height: u32, sink: anytype) void {
    var s: [3]V3f32 = undefined;
    var f: [3]Fixed = undefined;
    for (v, &s, &f) |vert, *sc, *fx| {
        sc.* = camera.toScreen(vert.pos, width, height) orelse return;
        fx.* = .{ snap(sc[0]), snap(sc[1]) };
    }
    var area = edge(f[0], f[1], f[2]);
    if (area == 0) return;
    // counterclockwise as seen, clockwise in y-down coordinates: negative
    const front = area < 0;
    if ((cull == .back and !front) or (cull == .front and front)) return;
    // clockwise from here on
    var o = [3]usize{ 0, 1, 2 };
    if (area < 0) {
        o = .{ 0, 2, 1 };
        area = -area;
    }
    const p = [3]Fixed{ f[o[0]], f[o[1]], f[o[2]] };
    const owns = [3]bool{ topLeft(p[1], p[2]), topLeft(p[2], p[0]), topLeft(p[0], p[1]) };
    var lo: Fixed = .{ @min(p[0][0], p[1][0], p[2][0]), @min(p[0][1], p[1][1], p[2][1]) };
    var hi: Fixed = .{ @max(p[0][0], p[1][0], p[2][0]), @max(p[0][1], p[1][1], p[2][1]) };
    // the pixels whose centers can be inside, on the surface
    for (&lo, &hi, [2]u32{ width, height }) |*l, *h, size| {
        l.* = @max(0, -@divFloor(sub / 2 - l.*, sub));
        h.* = @min(@as(i64, size) - 1, @divFloor(h.* - sub / 2, sub));
    }
    if (lo[0] > hi[0] or lo[1] > hi[1]) return;

    const inv_area = 1 / @as(f32, @floatFromInt(area));
    var inv_w: [3]f32 = undefined;
    for (&inv_w, o) |*iw, k| iw.* = 1 / v[k].pos[3];
    var y = lo[1];
    while (y <= hi[1]) : (y += 1) {
        var x = lo[0];
        while (x <= hi[0]) : (x += 1) {
            const c: Fixed = .{ x * sub + sub / 2, y * sub + sub / 2 };
            const w = [3]i64{ edge(p[1], p[2], c), edge(p[2], p[0], c), edge(p[0], p[1], c) };
            const inside = for (w, owns) |wi, own| {
                if (wi < 0 or (wi == 0 and !own)) break false;
            } else true;
            if (!inside) continue;
            var l: [3]f32 = undefined;
            for (&l, w) |*li, wi| li.* = @as(f32, @floatFromInt(wi)) * inv_area;
            var depth: f32 = 0;
            var q: f32 = 0;
            var color: V4f32 = @splat(0);
            var uv: V2f32 = @splat(0);
            for (l, inv_w, o) |li, iw, k| {
                depth += li * s[k][2];
                const pw = li * iw;
                q += pw;
                color += v[k].color * @as(V4f32, @splat(pw));
                uv += v[k].uv * @as(V2f32, @splat(pw));
            }
            sink.fragment(.{ .x = @intCast(x), .y = @intCast(y), .depth = depth, .color = color / @as(V4f32, @splat(q)), .uv = uv / @as(V2f32, @splat(q)) });
        }
    }
}
