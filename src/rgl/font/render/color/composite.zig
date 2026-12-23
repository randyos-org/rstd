//! `COLR`'s compositing and blending modes on colors with premultiplied
//! alpha: the operators and blend functions of W3C Compositing and Blending
//! Level 1, which the table names.

const std = @import("std");
const Mode = @import("../../sfnt/tables/colr/paint.zig").Mode;

/// Red, green, blue, each times alpha, and alpha.
pub const V4 = @Vector(4, f32);
const V3 = @Vector(3, f32);

/// `s` on `d`.
pub fn over(s: V4, d: V4) V4 {
    return s + d * splat(1 - s[3]);
}

/// `s`, the source, with `d`, the backdrop.
pub fn blend(mode: Mode, s: V4, d: V4) V4 {
    const sa = s[3];
    const da = d[3];
    return switch (mode) {
        .clear => splat(0),
        .src => s,
        .dest => d,
        .src_over => over(s, d),
        .dest_over => over(d, s),
        .src_in => s * splat(da),
        .dest_in => d * splat(sa),
        .src_out => s * splat(1 - da),
        .dest_out => d * splat(1 - sa),
        .src_atop => s * splat(da) + d * splat(1 - sa),
        .dest_atop => d * splat(sa) + s * splat(1 - da),
        .xor => s * splat(1 - da) + d * splat(1 - sa),
        .plus => @min(s + d, splat(1)),
        else => {
            const b = mixed(mode, straight(s), straight(d)) * @as(V3, @splat(sa * da));
            const c = rgb(s) * @as(V3, @splat(1 - da)) + rgb(d) * @as(V3, @splat(1 - sa)) + b;
            return .{ c[0], c[1], c[2], sa + da - sa * da };
        },
    };
}

/// The blend function B(cb, cs) on colors without their alpha.
fn mixed(mode: Mode, s: V3, d: V3) V3 {
    switch (mode) {
        .hsl_hue => return setLum(setSat(s, sat(d)), lum(d)),
        .hsl_saturation => return setLum(setSat(d, sat(s)), lum(d)),
        .hsl_color => return setLum(s, lum(d)),
        .hsl_luminosity => return setLum(d, lum(s)),
        else => {},
    }
    var out: V3 = undefined;
    inline for (0..3) |i| out[i] = channel(mode, s[i], d[i]);
    return out;
}

fn channel(mode: Mode, s: f32, d: f32) f32 {
    return switch (mode) {
        .screen => s + d - s * d,
        .overlay => hardLight(d, s),
        .darken => @min(s, d),
        .lighten => @max(s, d),
        .color_dodge => if (d == 0) 0 else if (s >= 1) 1 else @min(1, d / (1 - s)),
        .color_burn => if (d >= 1) 1 else if (s <= 0) 0 else 1 - @min(1, (1 - d) / s),
        .hard_light => hardLight(s, d),
        .soft_light => softLight(s, d),
        .difference => @abs(s - d),
        .exclusion => s + d - 2 * s * d,
        .multiply => s * d,
        else => s,
    };
}

fn hardLight(s: f32, d: f32) f32 {
    if (s <= 0.5) return 2 * s * d;
    const t = 2 * s - 1;
    return t + d - t * d;
}

fn softLight(s: f32, d: f32) f32 {
    if (s <= 0.5) return d - (1 - 2 * s) * d * (1 - d);
    const g = if (d <= 0.25) ((16 * d - 12) * d + 4) * d else @sqrt(d);
    return d + (2 * s - 1) * (g - d);
}

fn lum(c: V3) f32 {
    return 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2];
}

fn sat(c: V3) f32 {
    return @reduce(.Max, c) - @reduce(.Min, c);
}

/// `c` with luminosity `l`, brought back into range (`SetLum`, `ClipColor`).
fn setLum(c: V3, l: f32) V3 {
    var out = c + @as(V3, @splat(l - lum(c)));
    const m = lum(out);
    const lo = @reduce(.Min, out);
    const hi = @reduce(.Max, out);
    const mm: V3 = @splat(m);
    if (lo < 0) out = mm + (out - mm) * @as(V3, @splat(m / (m - lo)));
    if (hi > 1) out = mm + (out - mm) * @as(V3, @splat((1 - m) / (hi - m)));
    return out;
}

/// `c` with saturation `s`: its smallest channel 0, its largest `s`.
fn setSat(c: V3, s: f32) V3 {
    const lo = @reduce(.Min, c);
    const hi = @reduce(.Max, c);
    if (hi <= lo) return @splat(0);
    return (c - @as(V3, @splat(lo))) * @as(V3, @splat(s / (hi - lo)));
}

fn straight(c: V4) V3 {
    if (c[3] <= 0) return @splat(0);
    return rgb(c) / @as(V3, @splat(c[3]));
}

fn rgb(c: V4) V3 {
    return .{ c[0], c[1], c[2] };
}

fn splat(v: f32) V4 {
    return @splat(v);
}
