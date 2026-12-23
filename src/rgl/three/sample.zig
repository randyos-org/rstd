//! Texture sampling for rgl's 3-D drawing (#817): an `RgbaImage` at texture
//! coordinates, nearest or bilinear, repeating or clamped at the edges.

const std = @import("std");
const RgbaImage = @import("../image.zig").RgbaImage;
const RGBA = @import("../color/__root__.zig").RGBA;
const vector = @import("../../math/linalg/__root__.zig").vector;

const V2f32 = vector.V2f32;
const V4f32 = vector.V4f32;

pub const Filter = enum { nearest, bilinear };
pub const Wrap = enum { repeat, clamp };

pub const Sampler = struct {
    filter: Filter = .nearest,
    wrap: Wrap = .repeat,
};

/// `img` at `uv`, (0, 0) its top-left corner and (1, 1) its bottom-right, as
/// colors in 0 to 1.
pub fn sample(img: *const RgbaImage, uv: V2f32, s: Sampler) V4f32 {
    const w: f32 = @floatFromInt(img.width);
    const h: f32 = @floatFromInt(img.height);
    // texel centers at half-integers
    const x = uv[0] * w - 0.5;
    const y = uv[1] * h - 0.5;
    if (s.filter == .nearest) return unit(img.getPixel(nearestIndex(uv[0], img.width, s.wrap), nearestIndex(uv[1], img.height, s.wrap)));
    const x0 = @floor(x);
    const y0 = @floor(y);
    const fx: V4f32 = @splat(x - x0);
    const fy: V4f32 = @splat(y - y0);
    const top = lerp(texel(img, x0, y0, s.wrap), texel(img, x0 + 1, y0, s.wrap), fx);
    const bottom = lerp(texel(img, x0, y0 + 1, s.wrap), texel(img, x0 + 1, y0 + 1, s.wrap), fx);
    return lerp(top, bottom, fy);
}

/// The texel at whole coordinates `x`, `y`, wrapped onto `img`.
fn texel(img: *const RgbaImage, x: f32, y: f32, wrap: Wrap) V4f32 {
    return unit(img.getPixel(index(x, img.width, wrap), index(y, img.height, wrap)));
}

/// A texel's channels in 0 to 1.
pub fn unit(c: RGBA) V4f32 {
    return V4f32{ @floatFromInt(c.r), @floatFromInt(c.g), @floatFromInt(c.b), @floatFromInt(c.a) } / @as(V4f32, @splat(255));
}

/// The texel along an axis of `n` texels that a nearest sample at
/// texture coordinate `t` takes, wrapped: the one `t` falls in, as a GPU
/// takes it.
pub fn nearestIndex(t: f32, n: u32, wrap: Wrap) u32 {
    return index(@floor(t * @as(f32, @floatFromInt(n))), n, wrap);
}

fn index(v: f32, n: u32, wrap: Wrap) u32 {
    const nf: f32 = @floatFromInt(n);
    const i = switch (wrap) {
        .repeat => v - nf * @floor(v / nf),
        .clamp => std.math.clamp(v, 0, nf - 1),
    };
    // a NaN or rounding past the end lands on the last texel
    return @min(std.math.lossyCast(u32, i), n - 1);
}

fn lerp(a: V4f32, b: V4f32, t: V4f32) V4f32 {
    return a + (b - a) * t;
}

test {
    _ = @import("_test/sample.zig");
}
