//! Tests of `../quaternion.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vector = rstd.math.linalg.vector;
const matrix = rstd.math.linalg.matrix;
const dcm = rstd.math.linalg.dcm;
const quaternion = rstd.math.linalg.quaternion;

const Q = quaternion.Quat(f64);
const M = matrix.StaticMat(3, 3, f64);
const tolerance = 1e-14;

fn expectMat(expected: M, actual: M) !void {
    for (0..3) |j| for (0..3) |i| try std.testing.expectApproxEqAbs(expected.data[j][i], actual.data[j][i], tolerance);
}

fn expectQuat(expected: Q, actual: Q) !void {
    inline for (0..4) |i| try std.testing.expectApproxEqAbs(expected[i], actual[i], tolerance);
}

test "quaternion: a turn about z is the frame rotation about axis 3" {
    const q = quaternion.axisAngleToQuat(f64, .{ 0, 0, 2 }, 0.4);
    try expectMat(dcm.rotMat(f64, 0.4, .z), quaternion.quatToDcm(f64, q));
    try expectQuat(.{ 0, 0, @sin(0.2), @cos(0.2) }, q);
}

test "quaternion: every branch of the DCM conversion round-trips" {
    // one case per largest component: x, y, z, then w
    const axes = [_]vector.Vec(3, f64){ .{ 1, 0.1, -0.2 }, .{ 0.1, 1, 0.3 }, .{ -0.2, 0.1, 1 }, .{ 0.5, -0.3, 0.2 } };
    const angles = [_]f64{ 3.0, 3.1, 2.9, 0.3 };
    for (axes, angles) |axis, angle| {
        const q = quaternion.axisAngleToQuat(f64, axis, angle);
        try expectQuat(q, quaternion.dcmToQuat(f64, quaternion.quatToDcm(f64, q)));
    }
    // a quaternion of negative w comes back with w >= 0
    const q = quaternion.axisAngleToQuat(f64, .{ 1, 2, 3 }, 5.0);
    const back = quaternion.dcmToQuat(f64, quaternion.quatToDcm(f64, q));
    try std.testing.expect(back[3] >= 0);
    try expectQuat(-q, back);
}

test "quaternion: products chain as the DCMs do" {
    const a = quaternion.axisAngleToQuat(f64, .{ 1, 2, 3 }, 0.7);
    const b = quaternion.axisAngleToQuat(f64, .{ -1, 0.5, 2 }, 1.9);
    const product = matrix.mxm(quaternion.quatToDcm(f64, a), quaternion.quatToDcm(f64, b));
    try expectMat(product, quaternion.quatToDcm(f64, quaternion.qxq(f64, a, b)));
    try expectQuat(.{ 0, 0, 0, 1 }, quaternion.qxq(f64, a, quaternion.qconj(f64, a)));
    try std.testing.expectApproxEqAbs(1.0, quaternion.qmag(quaternion.qnorm(f64, .{ 1, 2, 3, 4 })), tolerance);
}

test "quaternion: the difference of two turns about one axis" {
    const q_ab = quaternion.axisAngleToQuat(f64, .{ 1, 1, 0 }, 0.3);
    const q_ac = quaternion.axisAngleToQuat(f64, .{ 1, 1, 0 }, 1.0);
    const axis, const angle = try quaternion.quatToAxisAngle(f64, quaternion.quatDiff(f64, q_ab, q_ac));
    try std.testing.expectApproxEqAbs(0.7, angle, tolerance);
    const r = @sqrt(0.5);
    inline for (0..3) |i| try std.testing.expectApproxEqAbs(([3]f64{ r, r, 0 })[i], axis[i], tolerance);
    _, const none = try quaternion.quatToAxisAngle(f64, .{ 0, 0, 0, 1 });
    try std.testing.expectEqual(0.0, none);
}
