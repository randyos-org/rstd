//! Tests of the 3-vector functions in `../vector/__root__.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vector = rstd.math.linalg.vector;

const V = vector.Vec(3, f64);

fn expectVec(expected: V, actual: V, within: f64) !void {
    inline for (0..3) |i| try std.testing.expectApproxEqAbs(expected[i], actual[i], within);
}

test "vec3: the unit vector of zero is zero" {
    try expectVec(.{ 0, 0, 0 }, vector.hat(f64, 0, .{ 0, 0, 0 }), 0);
    const vec, const mag2, const mag, const hat = vector.vecmaghat(f64, .{ 3, 0, 4 });
    try expectVec(.{ 3, 0, 4 }, vec, 0);
    try std.testing.expectEqual(25.0, mag2);
    try std.testing.expectEqual(5.0, mag);
    try expectVec(.{ 0.6, 0, 0.8 }, hat, 1e-15);
    try std.testing.expectEqual(5.0, vector.mag(@as(V, .{ 0, -3, 4 })));
}

test "vec3: the projection and the perpendicular part add up to the vector" {
    const a: V = .{ 1e300, -2e300, 3e300 };
    const b: V = .{ 4e-300, 5e-300, -1e-300 };
    const sum = vector.vecProjWrt(f64, a, b) + vector.perpToProjVec(f64, a, b);
    try expectVec(a / @as(V, @splat(1e300)), sum / @as(V, @splat(1e300)), 1e-14);
    try std.testing.expectApproxEqAbs(0.0, vector.dot(vector.perpToProjVec(f64, .{ 1, 2, 3 }, .{ 4, 5, -1 }), V{ 4, 5, -1 }), 1e-14);
    try expectVec(.{ 1, 2, 3 }, vector.perpToProjVec(f64, .{ 1, 2, 3 }, .{ 0, 0, 0 }), 0);
    try expectVec(.{ 0, 0, 0 }, vector.vecProjWrt(f64, .{ 1, 2, 3 }, .{ 0, 0, 0 }), 0);
}

test "vec3: angles near zero and pi keep their digits" {
    const tiny = 1e-10;
    try std.testing.expectApproxEqRel(tiny, try vector.angleBtwn(f64, .{ 1, 0, 0 }, .{ @cos(tiny), @sin(tiny), 0 }), 1e-9);
    try std.testing.expectApproxEqRel(std.math.pi - tiny, try vector.angleBtwn(f64, .{ 1, 0, 0 }, .{ -@cos(tiny), @sin(tiny), 0 }), 1e-15);
    try std.testing.expectEqual(std.math.pi / 2.0, try vector.angleBtwn(f64, .{ 1, 0, 0 }, .{ 0, 3, 0 }));
    try std.testing.expectEqual(0.0, try vector.angleBtwn(f64, .{ 1, 0, 0 }, .{ 0, 0, 0 }));
}

test "vec3: transit angles take their sign from the normal" {
    const lead = try vector.transitAngle(f64, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, false);
    try std.testing.expectApproxEqAbs(std.math.pi / 2.0, lead, 1e-15);
    const lag = try vector.transitAngle(f64, .{ 0, 1, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 }, true);
    try std.testing.expectApproxEqAbs(3 * std.math.pi / 2.0, lag, 1e-15);
}

test "vec3: rates match finite differences" {
    const v: V = .{ 1, -2, 0.5 };
    const vdot: V = .{ 0.3, 0.1, -0.7 };
    const w: V = .{ -0.4, 0.9, 2 };
    const wdot: V = .{ 0.2, -0.5, 0.6 };
    const h: V = @splat(1e-6);
    const two_h: V = @splat(2e-6);
    _, _, _, const hat_plus = vector.vecmaghat(f64, v + vdot * h);
    _, _, _, const hat_minus = vector.vecmaghat(f64, v - vdot * h);
    _, _, _, _, _, _, _, const hatdot, _ = vector.vecmaghatdot(f64, v, vdot);
    try expectVec((hat_plus - hat_minus) / two_h, hatdot, 1e-9);
    const cross_fd = (vector.cross(v + vdot * h, w + wdot * h) - vector.cross(v - vdot * h, w - wdot * h)) / two_h;
    try expectVec(cross_fd, vector.crossdot(f64, v, vdot, w, wdot), 1e-9);
}
