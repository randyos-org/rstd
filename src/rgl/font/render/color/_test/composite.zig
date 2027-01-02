//! Tests: the compositing and blending modes.

const std = @import("std");
const rstd = @import("rstd");
const composite = rstd.rgl.font.render.color.composite;
const Mode = @import("../../../sfnt/tables/colr/paint.zig").Mode;

const testing = std.testing;
const V4 = composite.V4;

fn near(want: V4, got: V4) !void {
    inline for (0..4) |i| try testing.expectApproxEqAbs(want[i], got[i], 1e-5);
}

test "composite: the operators on half-transparent colors" {
    const s: V4 = .{ 0.5, 0, 0, 0.5 };
    const d: V4 = .{ 0, 0.25, 0, 0.25 };
    try near(.{ 0.5, 0.125, 0, 0.625 }, composite.blend(.src_over, s, d));
    try near(.{ 0.375, 0.25, 0, 0.625 }, composite.blend(.dest_over, s, d));
    try near(.{ 0.125, 0, 0, 0.125 }, composite.blend(.src_in, s, d));
    try near(.{ 0, 0.125, 0, 0.125 }, composite.blend(.dest_in, s, d));
    try near(.{ 0.375, 0, 0, 0.375 }, composite.blend(.src_out, s, d));
    try near(.{ 0, 0.125, 0, 0.125 }, composite.blend(.dest_out, s, d));
    try near(.{ 0.125, 0.125, 0, 0.25 }, composite.blend(.src_atop, s, d));
    try near(.{ 0.375, 0.125, 0, 0.5 }, composite.blend(.dest_atop, s, d));
    try near(.{ 0.375, 0.125, 0, 0.5 }, composite.blend(.xor, s, d));
    try near(.{ 0.5, 0.25, 0, 0.75 }, composite.blend(.plus, s, d));
    try near(@splat(0), composite.blend(.clear, s, d));
}

test "composite: the blend functions on opaque colors" {
    const s: V4 = .{ 0.75, 0.25, 0.5, 1 };
    const d: V4 = .{ 0.5, 0.5, 0.16, 1 };
    try near(.{ 0.375, 0.125, 0.08, 1 }, composite.blend(.multiply, s, d));
    try near(.{ 0.875, 0.625, 0.58, 1 }, composite.blend(.screen, s, d));
    try near(.{ 0.75, 0.25, 0.16, 1 }, composite.blend(.hard_light, s, d));
    try near(.{ 0.5 + 0.5 * (@sqrt(0.5) - 0.5), 0.375, 0.16, 1 }, composite.blend(.soft_light, s, d));
    try near(.{ 0.25, 0.25, 0.34, 1 }, composite.blend(.difference, s, d));
    // over nothing, every blend is the source
    for (std.enums.values(Mode)) |mode| {
        if (@backingInt(mode) < @backingInt(Mode.screen)) continue;
        try near(s, composite.blend(mode, s, @splat(0)));
        try near(d, composite.blend(mode, @splat(0), d));
        const c = composite.blend(mode, s, d);
        inline for (0..4) |i| try testing.expect(c[i] >= -1e-5 and c[i] <= 1 + 1e-5);
    }
    // gray has no saturation, and keeps its luminosity
    try near(.{ 0.5, 0.5, 0.5, 1 }, composite.blend(.hsl_hue, s, .{ 0.5, 0.5, 0.5, 1 }));
}
