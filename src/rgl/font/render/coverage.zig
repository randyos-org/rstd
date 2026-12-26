//! How a glyph's coverage is made and shaded (issue N260): the antialiasing
//! mode, and DirectWrite's enhanced contrast and gamma applied to the
//! coverage. The defaults leave the exact area coverage as it is.

const std = @import("std");

pub const Antialias = enum {
    /// Exact area coverage, both ways.
    grayscale,
    /// Exact across, one sample per row at its center, as GDI and
    /// DirectWrite's GDI modes antialias (`render/sample.zig`).
    horizontal,
    /// On where a pixel's center is inside, as DirectWrite's `ALIASED` mode.
    aliased,
};

pub const Options = struct {
    antialias: Antialias = .grayscale,
    /// Coverage `a` becomes `a^(1/gamma)`: white blended on black in a space
    /// of this gamma, as DirectWrite's bitmap render target draws white text
    /// (measured, issue N260); 1 leaves it. Above 0 and at most 256, as
    /// DirectWrite takes it; clamped to 0.01 to 256.
    gamma: f32 = 1,
    /// DirectWrite's enhanced contrast `k`, applied before the gamma:
    /// `a * (k + 1) / (a * k + 1)` (`DWrite_EnhanceContrast`, microsoft/terminal
    /// `src/renderer/atlas/dwrite_helpers.hlsl` at 0d7bbd04, MIT); 0 leaves it,
    /// and below 0 is 0.
    contrast: f32 = 0,

    pub fn shades(o: Options) bool {
        return o.gamma != 1 or o.contrast != 0;
    }

    /// `a`, from 0 to 1, shaded.
    pub fn shade(o: Options, a: f32) f32 {
        const k = @max(o.contrast, 0);
        const c = a * (k + 1) / (a * k + 1);
        return std.math.pow(f32, c, 1 / std.math.clamp(o.gamma, 0.01, 256));
    }
};

/// Shades `pixels` in place through a table of `o.shade`.
pub fn apply(pixels: []u8, o: Options) void {
    if (!o.shades()) return;
    var table: [256]u8 = undefined;
    for (&table, 0..) |*t, i| {
        const a = @as(f32, @floatFromInt(i)) / 255;
        t.* = @intFromFloat(@round(std.math.clamp(o.shade(a), 0, 1) * 255));
    }
    for (pixels) |*p| p.* = table[p.*];
}
