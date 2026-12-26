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
const srgb8 = color.srgb8;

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
    // every pixel's alpha would be 0
    if (frame.opacity == 0 or clear(inst.colors)) return;

    // the pixels the transformed, sheared rectangle can reach
    const box = pixelBox(dst.width, dst.height, frame.group, inst) orelse return;
    if (texelsOnly(frame, inst) and box.x1 - box.x0 <= max_texel_columns) return drawTexels(dst, frame, inst, box);
    const half: PointF32 = .{ .x = size.x / 2 * frame.scale.x, .y = size.y / 2 * frame.scale.y };
    const inside = interior(frame, inst, half, box);

    var y = box.y0;
    while (y < box.y1) : (y += 1) {
        var x = box.x0;
        while (x < box.x1) : (x += 1) {
            if (inside) |in| if (x == in.x0 and y >= in.y0 and y < in.y1) {
                if (in.fill) |c| fillSpan(dst, y, x, in.x1, c);
                x = in.x1 - 1;
                continue;
            };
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

/// Whole pixels from (`x0`, `y0`) up to (`x1`, `y1`), the ends excluded.
pub const PixelBox = struct {
    x0: u32,
    y0: u32,
    x1: u32,
    y1: u32,

    pub fn overlaps(a: PixelBox, b: PixelBox) bool {
        return a.x0 < b.x1 and b.x0 < a.x1 and a.y0 < b.y1 and b.y0 < a.y1;
    }

    /// The overlap; null when there is none.
    pub fn intersect(a: PixelBox, b: PixelBox) ?PixelBox {
        if (!a.overlaps(b)) return null;
        return .{ .x0 = @max(a.x0, b.x0), .y0 = @max(a.y0, b.y0), .x1 = @min(a.x1, b.x1), .y1 = @min(a.y1, b.y1) };
    }

    /// The box around both.
    pub fn unite(a: PixelBox, b: PixelBox) PixelBox {
        return .{ .x0 = @min(a.x0, b.x0), .y0 = @min(a.y0, b.y0), .x1 = @max(a.x1, b.x1), .y1 = @max(a.y1, b.y1) };
    }

    pub fn bounds(self: PixelBox) Bounds {
        return .{ .min = .{ .x = @floatFromInt(self.x0), .y = @floatFromInt(self.y0) }, .max = .{ .x = @floatFromInt(self.x1), .y = @floatFromInt(self.y1) } };
    }
};

/// The widest instance `drawTexels` takes.
const max_texel_columns = 256;

/// Whether the shader gives `inst`'s pixels as its nearest texels times
/// one color: a texture sampled nearest, only moved, square, sharp, no
/// border and one color, the case of a glyph.
fn texelsOnly(frame: Frame, inst: Instance) bool {
    const m = frame.group.xform;
    if (m[0][0] != 1 or m[1][1] != 1 or m[0][1] != 0 or m[1][0] != 0) return false;
    if (frame.group.texture == null or inst.omit_texture or frame.group.filter != .nearest) return false;
    if (inst.shear != 0 or inst.border_thickness > 0 or inst.edge_softness > 0.75) return false;
    for (inst.corner_radii) |r| if (r != 0) return false;
    for (inst.colors[1..]) |c| if (!std.meta.eql(c, inst.colors[0])) return false;
    // finite, so that the shader's terms that vanish here do vanish
    for (inst.colors[0].toArray()) |c| if (!std.math.isFinite(c)) return false;
    return std.math.isFinite(frame.opacity) and std.math.isFinite(m[0][2]) and std.math.isFinite(m[1][2]);
}

/// `shade` and `blend` for an instance `texelsOnly` takes: the same
/// arithmetic, with the texel's column found once a column and its row
/// once a row.
fn drawTexels(dst: *RgbaImage, frame: Frame, inst: Instance, box: PixelBox) void {
    // zwanzig-disable-next-line optional-unwrap -- texelsOnly checked it
    const texture = frame.group.texture.?;
    const m = frame.group.xform;
    const tw: f32 = @floatFromInt(texture.width);
    const th: f32 = @floatFromInt(texture.height);
    const src_size = inst.src.size();
    const tint = inst.colors[0].toArray();
    var columns: [max_texel_columns]?u32 = undefined;
    for (columns[0 .. box.x1 - box.x0], box.x0..) |*col, x| {
        const px = @as(f32, @floatFromInt(x)) + 0.5 - m[0][2];
        const u = (px - inst.dst.min.x) / (inst.dst.max.x - inst.dst.min.x);
        col.* = if (u >= 0 and u < 1) sample.nearestIndex((inst.src.min.x + u * src_size.x) / tw, texture.width, .repeat) else null;
    }
    for (box.y0..box.y1) |y| {
        const py = @as(f32, @floatFromInt(y)) + 0.5 - m[1][2];
        const v = (py - inst.dst.min.y) / (inst.dst.max.y - inst.dst.min.y);
        if (!(v >= 0 and v < 1)) continue;
        const ty = sample.nearestIndex((inst.src.min.y + v * src_size.y) / th, texture.height, .repeat);
        const texels = texture.row(ty);
        for (columns[0 .. box.x1 - box.x0], box.x0..) |col, x| {
            const t = texels[col orelse continue];
            if (t.a == 0) continue;
            const s = sample.unit(t);
            var c: V4f32 = .{ srgb8.decode(t.r), srgb8.decode(t.g), srgb8.decode(t.b), s[3] };
            c *= tint;
            c[3] *= frame.opacity;
            blend(dst, @intCast(x), @intCast(y), c);
        }
    }
}

/// The pixels well inside a rectangle that is only moved, untextured and of
/// one color, where the shader would give that color (a fill) or nothing (a
/// border's middle), with a pixel of margin against rounding.
const Interior = struct { x0: u32, y0: u32, x1: u32, y1: u32, fill: ?V4f32 };

fn interior(frame: Frame, inst: Instance, half: PointF32, box: PixelBox) ?Interior {
    const m = frame.group.xform;
    if (m[0][0] != 1 or m[1][1] != 1 or m[0][1] != 0 or m[1][0] != 0) return null;
    if (inst.shear != 0 or !(inst.dst.min.x < inst.dst.max.x and inst.dst.min.y < inst.dst.max.y)) return null;
    if (frame.group.texture != null and !inst.omit_texture) return null;
    for (inst.colors[1..]) |c| if (!std.meta.eql(c, inst.colors[0])) return null;
    const r = @max(@max(inst.corner_radii[0], inst.corner_radii[1]), @max(inst.corner_radii[2], inst.corner_radii[3]));
    const bt = inst.border_thickness;
    // as `shade` measures: the inset box, less the border and its radius for a border
    const less = 2 * inst.edge_softness + (if (bt > 0) bt + @max(r - bt, 0) else r) + 1;
    const lx = half.x - less;
    const ly = half.y - less;
    if (!(lx > 0 and ly > 0)) return null;
    const cx = (inst.dst.min.x + inst.dst.max.x) / 2 + m[0][2];
    const cy = (inst.dst.min.y + inst.dst.max.y) / 2 + m[1][2];
    const x0 = @max(@ceil(cx - lx - 0.5), @as(f32, @floatFromInt(box.x0)));
    const y0 = @max(@ceil(cy - ly - 0.5), @as(f32, @floatFromInt(box.y0)));
    const x1 = @min(@floor(cx + lx - 0.5) + 1, @as(f32, @floatFromInt(box.x1)));
    const y1 = @min(@floor(cy + ly - 0.5) + 1, @as(f32, @floatFromInt(box.y1)));
    if (!(x0 < x1 and y0 < y1)) return null;
    var fill: ?V4f32 = null;
    if (bt <= 0) {
        var c = inst.colors[0].toArray();
        c[3] *= frame.opacity;
        fill = c;
    }
    return .{ .x0 = @intFromFloat(x0), .y0 = @intFromFloat(y0), .x1 = @intFromFloat(x1), .y1 = @intFromFloat(y1), .fill = fill };
}

/// The pixels of a `width` by `height` target that `inst`, in `group`,
/// can reach: the box around it transformed, sheared and clipped; null
/// when there are none.
pub fn pixelBox(width: u32, height: u32, group: Group, inst: Instance) ?PixelBox {
    const m = group.xform;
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
    if (group.clip) |clip| {
        // whole pixels, as a scissor rectangle
        lo = .{ .x = @max(lo.x, @trunc(clip.min.x)), .y = @max(lo.y, @trunc(clip.min.y)) };
        hi = .{ .x = @min(hi.x, @trunc(clip.max.x)), .y = @min(hi.y, @trunc(clip.max.y)) };
    }
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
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
            // a nearest texel is a whole byte, decoded by table
            c = if (frame.group.filter == .nearest) .{
                srgb8.decode(texelByte(s[0])),
                srgb8.decode(texelByte(s[1])),
                srgb8.decode(texelByte(s[2])),
                s[3],
            } else .{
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

fn clear(colors: [4]RGBAf32) bool {
    for (colors) |c| if (c.a != 0) return false;
    return true;
}

/// Pixels `x0` to `x1` of row `y` blended with `c`; when opaque, written.
/// A run of pixels alike under it is blended once.
fn fillSpan(dst: *RgbaImage, y: u32, x0: u32, x1: u32, c: V4f32) void {
    const a = std.math.clamp(c[3], 0, 1);
    const row = dst.row(y)[x0..x1];
    if (a == 1) {
        const p: color.RGBA = .{ .r = srgb8.encode(c[0]), .g = srgb8.encode(c[1]), .b = srgb8.encode(c[2]), .a = 255 };
        @memset(row, p);
        return;
    }
    if (a == 0) return;
    var under: u32 = 0;
    var out: color.RGBA = undefined;
    var known = false;
    for (row) |*p| {
        const bits: u32 = @bitCast(p.*);
        if (!known or bits != under) {
            under = bits;
            out = over(c, a, p.*);
            known = true;
        }
        p.* = out;
    }
}

/// The byte a nearest sample came from.
fn texelByte(v: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
}

fn blend(dst: *RgbaImage, x: u32, y: u32, c: V4f32) void {
    const a = std.math.clamp(c[3], 0, 1);
    if (a == 0) return;
    const p = dst.at(x, y);
    p.* = over(c, a, p.*);
}

/// `c` with alpha `a`, in (0, 1], over `under`.
fn over(c: V4f32, a: f32, under: color.RGBA) color.RGBA {
    const rest = 1 - a;
    return .{
        .r = srgb8.encode(c[0] * a + srgb8.decode(under.r) * rest),
        .g = srgb8.encode(c[1] * a + srgb8.decode(under.g) * rest),
        .b = srgb8.encode(c[2] * a + srgb8.decode(under.b) * rest),
        .a = color.floatToByte(a + color.byteToFloat(under.a) * rest),
    };
}

test {
    _ = @import("_test/rect.zig");
}
