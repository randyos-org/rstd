//! HSV colors, in floats, drawn through HSL, and taken from RGB.

const std = @import("std");
const hsl = @import("hsl.zig");
const rgb = @import("rgb.zig");
const clamp = std.math.clamp;
const HSLAf32 = hsl.HSLAf32;
const RGBAf32 = rgb.RGBAf32;

pub const HSVAf32 = packed struct {
    const Self = @This();
    h: f32,
    s: f32,
    v: f32,
    a: f32,

    /// The same color by lightness; saturation and value clamped to [0, 1].
    pub fn toHSLAf32(self: Self) HSLAf32 {
        const s = clamp(self.s, 0, 1);
        const v = clamp(self.v, 0, 1);
        const l = v * (1 - s / 2);
        const sl: f32 = if (l == 0 or l == 1) 0 else (v - l) / @min(l, 1 - l);
        return .{ .h = self.h, .s = sl, .l = l, .a = self.a };
    }

    pub fn toRGBAf32(self: Self) RGBAf32 {
        return self.toHSLAf32().toRGBAf32();
    }

    /// The same color by value; channels clamped to [0, 1], and the hue 0
    /// where there is none.
    pub fn fromRGBAf32(c: RGBAf32) Self {
        const v = clamp(@max(c.r, c.g, c.b), 0, 1);
        const chroma = v - clamp(@min(c.r, c.g, c.b), 0, 1);
        const s: f32 = if (v == 0) 0 else chroma / v;
        return .{ .h = c.toHSLAf32().h, .s = s, .v = v, .a = clamp(c.a, 0, 1) };
    }
};
