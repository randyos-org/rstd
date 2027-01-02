//! Tests: gradients' colors at points.

const std = @import("std");
const rstd = @import("rstd");
const Gradient = rstd.rgl.font.render.color.Gradient;

const testing = std.testing;
const V2 = @Vector(2, f64);

const black_to_white = [_]Gradient.Stop{ .{ .offset = 0, .color = .{ 0, 0, 0, 1 } }, .{ .offset = 1, .color = .{ 1, 1, 1, 1 } } };

fn value(g: Gradient, p: V2) f32 {
    return g.at(p)[0];
}

test "gradient: linear, across the line its third point gives, in linear light" {
    // p2 across the line: colors change along x alone
    const shape = Gradient.linear(.{ 0, 0 }, .{ 10, 0 }, .{ 0, 5 }) orelse return error.TestExpectedShape;
    var g: Gradient = .{ .stops = &black_to_white, .extend = .pad, .shape = shape };
    try testing.expectEqual(@as(f32, 0), value(g, .{ -3, 0 }));
    try testing.expectApproxEqAbs(@as(f32, 1), value(g, .{ 13, 8 }), 1e-6);
    // half the light is 0.735 sRGB-encoded
    try testing.expectApproxEqAbs(@as(f32, 0.7354), value(g, .{ 5, 100 }), 1e-3);
    g.extend = .repeat;
    try testing.expectApproxEqAbs(value(g, .{ 2, 0 }), value(g, .{ 12, 0 }), 1e-5);
    g.extend = .reflect;
    try testing.expectApproxEqAbs(value(g, .{ 8, 0 }), value(g, .{ 12, 0 }), 1e-5);
    // on the line itself there is no direction
    try testing.expectEqual(@as(?Gradient.Shape, null), Gradient.linear(.{ 0, 0 }, .{ 10, 0 }, .{ 5, 0 }));
    try testing.expectEqual(@as(?Gradient.Shape, null), Gradient.linear(.{ 0, 0 }, .{ 0, 0 }, .{ 5, 1 }));
}

test "gradient: radial between circles, and nothing outside a cone" {
    var g: Gradient = .{ .stops = &black_to_white, .extend = .pad, .shape = .{ .radial = .{ .c0 = .{ 0, 0 }, .r0 = 0, .dc = .{ 0, 0 }, .dr = 10 } } };
    try testing.expectApproxEqAbs(@as(f32, 0.7354), value(g, .{ 3, 4 }), 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 1), value(g, .{ 30, 4 }), 1e-6);
    // circles of one radius 10 apart: a band, nothing above it
    g.shape = .{ .radial = .{ .c0 = .{ 0, 0 }, .r0 = 1, .dc = .{ 10, 0 }, .dr = 0 } };
    try testing.expectEqual(@as(f32, 1), g.at(.{ 5, 0 })[3]);
    try testing.expectEqual(@as(f32, 0), g.at(.{ 5, 2 })[3]);
}

test "gradient: a sweep counterclockwise, and stops at one offset" {
    const step = [_]Gradient.Stop{ .{ .offset = 0, .color = .{ 0, 0, 0, 1 } }, .{ .offset = 0.5, .color = .{ 0, 0, 0, 1 } }, .{ .offset = 0.5, .color = .{ 1, 1, 1, 1 } } };
    const g: Gradient = .{ .stops = &step, .extend = .pad, .shape = .{ .sweep = .{ .center = .{ 0, 0 }, .start = 0, .span = 360 } } };
    try testing.expectEqual(@as(f32, 0), value(g, .{ 1, 1 }));
    try testing.expectApproxEqAbs(@as(f32, 1), value(g, .{ 1, -1 }), 1e-6);
    try testing.expect(!(Gradient{ .stops = step[1..], .extend = .repeat, .shape = g.shape }).draws());
}
