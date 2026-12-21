//! Rectangle instances: the one primitive an interface of panels, text and
//! icons is drawn with. A rectangle with a color and a radius at each
//! corner, an optional border, soft edges, a texture and a shear; a group
//! of them shares a texture, a transform, a clip and a transparency.
//!
//! After the RAD Debugger's `R_Rect2DInst` and `R_BatchGroup2DParams`
//! (`src/render/render_core.h`) and its rectangle shader
//! (`src/render/d3d11/render_d3d11.mdesk`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const RgbaImage = @import("image.zig").RgbaImage;
const color = @import("color/__root__.zig");
const geometry = @import("geometry.zig");
const sample = @import("three/sample.zig");
const vector = @import("../math/linalg/__root__.zig").vector;

const PointF32 = geometry.PointF32;
const RGBAf32 = color.RGBAf32;
const V4f32 = vector.V4f32;
const srgb = color.SrgbStd.gamma_law;

/// An axis-aligned box from `min` to `max`, in pixels.
pub const Bounds = struct {
    min: PointF32 = .zero,
    max: PointF32 = .zero,

    /// The box from corner `p` of size `s`.
    pub fn fromPosSize(p: PointF32, s: PointF32) Bounds {
        return .{ .min = p, .max = p.add(s) };
    }

    pub fn size(self: Bounds) PointF32 {
        return self.max.sub(self.min);
    }

    /// The minimum inclusive, the maximum exclusive (`contains_2f32`).
    pub fn contains(self: Bounds, p: PointF32) bool {
        return self.min.x <= p.x and p.x < self.max.x and self.min.y <= p.y and p.y < self.max.y;
    }

    /// The overlap; inverted when there is none (`intersect_2f32`).
    pub fn intersect(self: Bounds, other: Bounds) Bounds {
        return .{
            .min = .{ .x = @max(self.min.x, other.min.x), .y = @max(self.min.y, other.min.y) },
            .max = .{ .x = @min(self.max.x, other.max.x), .y = @min(self.max.y, other.max.y) },
        };
    }

    /// The box around both (`union_2f32`).
    pub fn unite(self: Bounds, other: Bounds) Bounds {
        return .{
            .min = .{ .x = @min(self.min.x, other.min.x), .y = @min(self.min.y, other.min.y) },
            .max = .{ .x = @max(self.max.x, other.max.x), .y = @max(self.max.y, other.max.y) },
        };
    }

    /// Grown by `by` on each side; shrunk when it is negative (`pad_2f32`).
    pub fn pad(self: Bounds, by: f32) Bounds {
        return .{ .min = .{ .x = self.min.x - by, .y = self.min.y - by }, .max = .{ .x = self.max.x + by, .y = self.max.y + by } };
    }

    pub fn center(self: Bounds) PointF32 {
        return .{ .x = (self.min.x + self.max.x) / 2, .y = (self.min.y + self.max.y) / 2 };
    }

    pub fn shift(self: Bounds, by: PointF32) Bounds {
        return .{ .min = self.min.add(by), .max = self.max.add(by) };
    }

    /// Both corners through `m` (the reference's `xform_3f32` on each), not
    /// the box around the transformed box.
    pub fn transform(self: Bounds, m: Transform) Bounds {
        return .{ .min = transformPoint(self.min, m), .max = transformPoint(self.max, m) };
    }
};

fn transformPoint(p: PointF32, m: Transform) PointF32 {
    return .{
        .x = m[0][0] * p.x + m[0][1] * p.y + m[0][2],
        .y = m[1][0] * p.x + m[1][1] * p.y + m[1][2],
    };
}

/// The corners in the order per-corner values are given: x first, then y
/// (the reference's `Corner_00`, `Corner_01`, `Corner_10`, `Corner_11`).
pub const Corner = enum(u2) { top_left, bottom_left, top_right, bottom_right };

pub const Instance = struct {
    dst: Bounds,
    /// The part of the group's texture drawn, in its pixels.
    src: Bounds = .{},
    /// Linear light, straight alpha, indexed by `Corner`; a value between
    /// corners is interpolated over the rectangle's two triangles.
    colors: [4]RGBAf32,
    /// Indexed by `Corner`, in pixels.
    corner_radii: [4]f32 = @splat(0),
    /// Above 0, only a border this thick is drawn.
    border_thickness: f32 = 0,
    /// The width, in pixels, over which the edges fade out.
    edge_softness: f32 = 0,
    /// Draw the colors alone, even when the group has a texture.
    omit_texture: bool = false,
    /// How far down the right edge is moved, in pixels.
    shear: f32 = 0,
};

/// Row-major, applied to the column (x, y, 1); only its first two rows are
/// used.
pub const Transform = [3][3]f32;
pub const identity: Transform = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };

pub const Group = struct {
    /// sRGB-encoded pixels, repeated past the edges; without one the
    /// instances draw their colors alone.
    texture: ?*const RgbaImage = null,
    filter: sample.Filter = .nearest,
    xform: Transform = identity,
    /// In target pixels, after the transform; nothing outside it is drawn.
    clip: ?Bounds = null,
    /// 0 draws the instances as they are, 1 not at all.
    transparency: f32 = 0,
};

/// Draws `instances` onto `dst`, whose pixels are sRGB-encoded: blended in
/// linear light, alpha over alpha (the reference, drawing to a window,
/// overwrites alpha).
pub fn drawPixels(dst: *RgbaImage, group: Group, instances: []const Instance) void {
    const m = group.xform;
    const det = m[0][0] * m[1][1] - m[0][1] * m[1][0];
    if (det == 0 or !std.math.isFinite(det)) return;
    const scale: PointF32 = .{
        .x = @sqrt(m[0][0] * m[0][0] + m[1][0] * m[1][0]),
        .y = @sqrt(m[0][1] * m[0][1] + m[1][1] * m[1][1]),
    };
    const frame: Frame = .{ .group = group, .det = det, .scale = scale, .opacity = 1 - group.transparency };
    for (instances) |inst| drawInstance(dst, frame, inst);
}

const Frame = struct {
    group: Group,
    det: f32,
    scale: PointF32,
    opacity: f32,
};

fn drawInstance(dst: *RgbaImage, frame: Frame, inst: Instance) void {
    const size: PointF32 = .{ .x = @abs(inst.dst.max.x - inst.dst.min.x), .y = @abs(inst.dst.max.y - inst.dst.min.y) };
    if (size.x == 0 or size.y == 0) return;

    // the pixels the transformed, sheared rectangle can reach
    const box = reach(dst, frame, inst) orelse return;
    const half: PointF32 = .{ .x = size.x / 2 * frame.scale.x, .y = size.y / 2 * frame.scale.y };

    var y = box.y0;
    while (y < box.y1) : (y += 1) {
        var x = box.x0;
        while (x < box.x1) : (x += 1) {
            // the pixel's center, back in the rectangle's own space
            const p = inverse(frame, .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 });
            const u = (p.x - inst.dst.min.x) / (inst.dst.max.x - inst.dst.min.x);
            const v = (p.y - inst.shear * u - inst.dst.min.y) / (inst.dst.max.y - inst.dst.min.y);
            if (!(u >= 0 and u < 1 and v >= 0 and v < 1)) continue;
            const c = shade(frame, inst, half, u, v) orelse continue;
            blend(dst, x, y, c);
        }
    }
}

const PixelBox = struct { x0: u32, y0: u32, x1: u32, y1: u32 };

fn reach(dst: *const RgbaImage, frame: Frame, inst: Instance) ?PixelBox {
    const m = frame.group.xform;
    const a = inst.dst.min;
    const b = inst.dst.max;
    const corners = [4]PointF32{
        a,
        .{ .x = a.x, .y = b.y },
        .{ .x = b.x, .y = a.y + inst.shear },
        .{ .x = b.x, .y = b.y + inst.shear },
    };
    var lo: PointF32 = .{ .x = std.math.inf(f32), .y = std.math.inf(f32) };
    var hi: PointF32 = .{ .x = -std.math.inf(f32), .y = -std.math.inf(f32) };
    for (corners) |c| {
        const tx = m[0][0] * c.x + m[0][1] * c.y + m[0][2];
        const ty = m[1][0] * c.x + m[1][1] * c.y + m[1][2];
        lo = .{ .x = @min(lo.x, tx), .y = @min(lo.y, ty) };
        hi = .{ .x = @max(hi.x, tx), .y = @max(hi.y, ty) };
    }
    if (frame.group.clip) |clip| {
        // whole pixels, as a scissor rectangle
        lo = .{ .x = @max(lo.x, @trunc(clip.min.x)), .y = @max(lo.y, @trunc(clip.min.y)) };
        hi = .{ .x = @min(hi.x, @trunc(clip.max.x)), .y = @min(hi.y, @trunc(clip.max.y)) };
    }
    const w: f32 = @floatFromInt(dst.width);
    const h: f32 = @floatFromInt(dst.height);
    const x0 = @max(@floor(lo.x), 0);
    const y0 = @max(@floor(lo.y), 0);
    const x1 = @min(@ceil(hi.x), w);
    const y1 = @min(@ceil(hi.y), h);
    // also false for a NaN
    if (!(x0 < x1 and y0 < y1)) return null;
    return .{ .x0 = @intFromFloat(x0), .y0 = @intFromFloat(y0), .x1 = @intFromFloat(x1), .y1 = @intFromFloat(y1) };
}

fn inverse(frame: Frame, p: PointF32) PointF32 {
    const m = frame.group.xform;
    const dx = p.x - m[0][2];
    const dy = p.y - m[1][2];
    return .{
        .x = (m[1][1] * dx - m[0][1] * dy) / frame.det,
        .y = (m[0][0] * dy - m[1][0] * dx) / frame.det,
    };
}

/// The reference's pixel shader: the color at (`u`, `v`) of the rectangle,
/// linear with straight alpha, or null where it draws nothing.
fn shade(frame: Frame, inst: Instance, half: PointF32, u: f32, v: f32) ?V4f32 {
    const softness = inst.edge_softness;
    const radius = cornerValue(f32, inst.corner_radii, u, v);
    const at: PointF32 = .{ .x = (2 * u - 1) * half.x, .y = (2 * v - 1) * half.y };
    const inset: PointF32 = .{ .x = half.x - 2 * softness, .y = half.y - 2 * softness };

    var border_t: f32 = 1;
    if (inst.border_thickness > 0) {
        const inner: PointF32 = .{ .x = inset.x - inst.border_thickness, .y = inset.y - inst.border_thickness };
        const s = distance(at, inner, @max(radius - inst.border_thickness, 0));
        border_t = smoothstep(2 * softness, s);
    }
    if (border_t < 0.001) return null;

    var corner_t: f32 = 1;
    if (radius > 0 or softness > 0.75) {
        corner_t = 1 - smoothstep(2 * softness, distance(at, inset, radius));
    }

    var c: V4f32 = @splat(1);
    if (frame.group.texture) |texture| {
        if (!inst.omit_texture) {
            const src_size = inst.src.size();
            const tw: f32 = @floatFromInt(texture.width);
            const th: f32 = @floatFromInt(texture.height);
            const uv = .{ (inst.src.min.x + u * src_size.x) / tw, (inst.src.min.y + v * src_size.y) / th };
            const s = sample.sample(texture, uv, .{ .filter = frame.group.filter, .wrap = .repeat });
            c = .{
                color.gammaDecodeChannel(srgb, s[0]),
                color.gammaDecodeChannel(srgb, s[1]),
                color.gammaDecodeChannel(srgb, s[2]),
                s[3],
            };
        }
    }
    const tint = cornerValue(V4f32, .{
        inst.colors[0].toArray(),
        inst.colors[1].toArray(),
        inst.colors[2].toArray(),
        inst.colors[3].toArray(),
    }, u, v);
    c *= tint;
    c[3] *= frame.opacity * corner_t * border_t;
    return c;
}

/// A per-corner value at (`u`, `v`), as the reference's two triangles
/// interpolate it: they meet on the diagonal from the top left to the
/// bottom right.
fn cornerValue(comptime T: type, values: [4]T, u: f32, v: f32) T {
    const tl = values[@backingInt(Corner.top_left)];
    const bl = values[@backingInt(Corner.bottom_left)];
    const tr = values[@backingInt(Corner.top_right)];
    const br = values[@backingInt(Corner.bottom_right)];
    if (T == f32) {
        return if (u <= v) tl + v * (bl - tl) + u * (br - bl) else tl + u * (tr - tl) + v * (br - tr);
    }
    const uu: T = @splat(u);
    const vv: T = @splat(v);
    return if (u <= v) tl + vv * (bl - tl) + uu * (br - bl) else tl + uu * (tr - tl) + vv * (br - tr);
}

/// The signed distance from `p` to a box of half size `half_size` around
/// the origin, its corners rounded by `r`.
fn distance(p: PointF32, half_size: PointF32, r: f32) f32 {
    const d: PointF32 = .{
        .x = @max(@abs(p.x) - half_size.x + r, 0),
        .y = @max(@abs(p.y) - half_size.y + r, 0),
    };
    return d.length() - r;
}

/// 0 at or below 0, 1 from `width` up, a smooth curve between; a step at 0
/// when `width` is 0.
fn smoothstep(width: f32, x: f32) f32 {
    if (width <= 0) return if (x > 0) 1 else 0;
    const t = std.math.clamp(x / width, 0, 1);
    return t * t * (3 - 2 * t);
}

fn blend(dst: *RgbaImage, x: u32, y: u32, c: V4f32) void {
    const a = std.math.clamp(c[3], 0, 1);
    if (a == 0) return;
    const under = dst.getPixel(x, y).toRGBAf32().toLinear(srgb);
    const over: RGBAf32 = .{
        .r = c[0] * a + under.r * (1 - a),
        .g = c[1] * a + under.g * (1 - a),
        .b = c[2] * a + under.b * (1 - a),
        .a = a + under.a * (1 - a),
    };
    dst.setPixel(x, y, over.toGammaEncoded(srgb).toRGBA());
}

test {
    _ = @import("_test/rect.zig");
}
