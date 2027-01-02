//! A source glyph placed in the output em: the transform and the advance.

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const sources = @import("sources.zig");
const outline = rstd.rgl.font.outline;

pub const Placed = struct { m: outline.Affine, advance: f64 };

/// The scale from source units to output units.
pub fn scaleOf(fit: types.Fit, font: types.Font, units_per_em: f64) f64 {
    return fit.scale * @as(f64, @floatFromInt(font.units_per_em)) / units_per_em;
}

/// Where `g`, whose ink is `ink`, goes in `font`.
pub fn place(fit: types.Fit, font: types.Font, g: sources.Glyph, ink: outline.Box) Placed {
    const k = scaleOf(fit, font, g.units_per_em);
    const em: f64 = @floatFromInt(font.units_per_em);
    const out_middle = (@as(f64, @floatFromInt(font.ascent)) + @as(f64, @floatFromInt(font.descent))) / 2;
    const ty = out_middle - k * switch (fit.y) {
        .em => (g.ascent + g.descent) / 2,
        .ink => ink.center()[1],
    };
    const width = k * ink.size()[0];
    const tx, const advance = switch (fit.x) {
        .origin => .{ 0, k * g.advance },
        .ink => .{ -k * ink.min[0], width },
        .center => .{ (em - width) / 2 - k * ink.min[0], em },
    };
    return .{ .m = .{ .a = k, .d = k, .e = tx, .f = ty }, .advance = advance };
}
