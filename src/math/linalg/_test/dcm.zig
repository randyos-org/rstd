//! Tests of `../dcm.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vector = rstd.math.linalg.vector;
const matrix = rstd.math.linalg.matrix;
const dcm = rstd.math.linalg.dcm;

const V = vector.Vec(3, f64);
const M = matrix.StaticMat(3, 3, f64);

fn expectMat(expected: M, actual: M, within: f64) !void {
    for (0..3) |j| for (0..3) |i| try std.testing.expectApproxEqAbs(expected.data[j][i], actual.data[j][i], within);
}

fn expectVec(expected: V, actual: V, within: f64) !void {
    inline for (0..3) |i| try std.testing.expectApproxEqAbs(expected[i], actual[i], within);
}

fn finiteDifference(plus: M, minus: M, h: f64) M {
    return matrix.scale(matrix.sub(plus, minus), 1 / (2 * h));
}

test "dcm: frame rotations about each axis" {
    const r = @sqrt(0.5);
    try expectMat(matrix.fromRows(M, .{ .{ 1, 0, 0 }, .{ 0, r, r }, .{ 0, -r, r } }), dcm.rotMat(f64, std.math.pi / 4.0, .x), 1e-15);
    const c30 = @sqrt(3.0) / 2.0;
    try expectMat(matrix.fromRows(M, .{ .{ c30, 0.5, 0 }, .{ -0.5, c30, 0 }, .{ 0, 0, 1 } }), dcm.rotMat(f64, std.math.pi / 6.0, .z), 1e-15);
    try expectVec(.{ 0, 0, 1 }, matrix.mxv(dcm.rotMat(f64, std.math.pi / 2.0, .y), @as(V, .{ 1, 0, 0 })), 1e-15);
    try expectMat(dcm.rotMat(f64, 0.8, .z), dcm.axisAngleToDcm(f64, .{ 0, 0, 1 }, 0.8), 1e-15);
}

test "dcm: Euler angles and their rates" {
    inline for (.{ .{ .z, .x, .z }, .{ .x, .y, .z }, .{ .z, .y, .x }, .{ .y, .z, .y } }) |axes| {
        const angles = [3]f64{ 0.4, -1.1, 2.3 };
        const dots: V = .{ 0.02, 0.5, -0.3 };
        const h = 1e-6;
        const s = dcm.eulerToMat(f64, angles[0], angles[1], angles[2], axes[0], axes[1], axes[2], dots);
        const once = matrix.mxm(dcm.rotMat(f64, angles[0], axes[0]), matrix.mxm(dcm.rotMat(f64, angles[1], axes[1]), dcm.rotMat(f64, angles[2], axes[2])));
        try expectMat(once, s.r, 1e-15);
        const plus = dcm.eulerToMat(f64, angles[0] + dots[0] * h, angles[1] + dots[1] * h, angles[2] + dots[2] * h, axes[0], axes[1], axes[2], null);
        const minus = dcm.eulerToMat(f64, angles[0] - dots[0] * h, angles[1] - dots[1] * h, angles[2] - dots[2] * h, axes[0], axes[1], axes[2], null);
        try expectMat(finiteDifference(plus.r, minus.r, h), s.rdot.?, 1e-9);
    }
}

test "dcm: a repeated middle axis folds into its neighbor" {
    const s = dcm.eulerToMat(f64, 0.3, 0.5, 0.2, .z, .z, .x, .{ 0.1, 0.2, 0.3 });
    const once = matrix.mxm(dcm.rotMat(f64, 0.8, .z), dcm.rotMat(f64, 0.2, .x));
    try expectMat(once, s.r, 1e-15);
    const h = 1e-6;
    const plus = dcm.eulerToMat(f64, 0.3 + 0.1 * h, 0.5 + 0.2 * h, 0.2 + 0.3 * h, .z, .z, .x, null);
    const minus = dcm.eulerToMat(f64, 0.3 - 0.1 * h, 0.5 - 0.2 * h, 0.2 - 0.3 * h, .z, .z, .x, null);
    try expectMat(finiteDifference(plus.r, minus.r, h), s.rdot.?, 1e-9);
}

test "dcm: the rate of a frame turning at a constant rate" {
    const omega = 0.25;
    const c = dcm.rotMat(f64, 0.8, .z);
    const h = 1e-6;
    const fd = finiteDifference(dcm.rotMat(f64, 0.8 + omega * h, .z), dcm.rotMat(f64, 0.8 - omega * h, .z), h);
    try expectMat(fd, dcm.dcmDot(f64, c, .{ 0, 0, omega }), 1e-9);
}

test "dcm: the rotation between two vectors" {
    const a: V = .{ 1, 2, -0.5 };
    const b: V = .{ -3, 0.2, 1 };
    const r = dcm.dcmBtwnVecs(f64, a, b);
    const ub = b / @as(V, @splat(@sqrt(vector.dot(b, b))));
    const la = @sqrt(vector.dot(a, a));
    try expectVec(ub * @as(V, @splat(la)), matrix.mxv(r, a), 1e-14);
}

test "dcm: TRIAD recovers a DCM" {
    const s = dcm.eulerToMat(f64, 0.3, 1.2, -0.7, .z, .y, .x, null);
    const r0: V = .{ 7000, 100, -50 };
    const v0: V = .{ -0.2, 7.5, 1.1 };
    try expectMat(s.r, dcm.dcmBtwnStates(f64, r0, v0, matrix.mxv(s.r, r0), matrix.mxv(s.r, v0)), 1e-14);
}

test "dcm: the difference of two frames" {
    const axis, const angle = try dcm.dcmDiffAxisAngle(f64, dcm.rotMat(f64, 0.3, .y), dcm.rotMat(f64, 0.8, .y));
    try std.testing.expectApproxEqAbs(0.5, angle, 1e-14);
    try expectVec(.{ 0, 1, 0 }, axis, 1e-14);
}

test "dcm: the frame of an axis and an in-plane vector" {
    const ax: V = .{ 2, 1, 0.5 };
    const inplane: V = .{ -0.3, 1, 0.2 };
    inline for (.{ .{ dcm.Axis.x, dcm.Axis.y }, .{ dcm.Axis.x, dcm.Axis.z }, .{ dcm.Axis.z, dcm.Axis.x }, .{ dcm.Axis.y, dcm.Axis.x } }) |pair| {
        const s = try dcm.axisAndInplaneToMat(f64, ax, pair[0], inplane, pair[1], null, null);
        try std.testing.expect(s.rdot == null);
        // the transpose turns the vectors into the new frame
        const to_frame = matrix.transpose(s.r);
        var along: V = @splat(0);
        along[comptime pair[0].index()] = @sqrt(vector.dot(ax, ax));
        try expectVec(along, matrix.mxv(to_frame, ax), 1e-14);
        const p = matrix.mxv(to_frame, inplane);
        try std.testing.expectApproxEqAbs(0.0, p[comptime 3 - pair[0].index() - pair[1].index()], 1e-14);
        try std.testing.expect(p[comptime pair[1].index()] > 0);
        try expectMat(matrix.eye(M), matrix.mxm(s.r, to_frame), 1e-14);
    }
    try std.testing.expectError(error.SameAxis, dcm.axisAndInplaneToMat(f64, ax, .x, inplane, .x, null, null));
}

test "dcm: the rate of the frame of an axis and an in-plane vector" {
    const ax: V = .{ 7000, -300, 20 };
    const axdot: V = .{ 0.4, 7.4, -1.1 };
    const inplane: V = .{ 0.1, 7.5, 0.3 };
    const indot: V = .{ -0.008, 0.0004, 0.002 };
    const h = 1e-3;
    const dt: V = @splat(h);
    inline for (.{ .{ dcm.Axis.x, dcm.Axis.y }, .{ dcm.Axis.x, dcm.Axis.z } }) |pair| {
        const s = try dcm.axisAndInplaneToMat(f64, ax, pair[0], inplane, pair[1], axdot, indot);
        const plus = try dcm.axisAndInplaneToMat(f64, ax + axdot * dt, pair[0], inplane + indot * dt, pair[1], null, null);
        const minus = try dcm.axisAndInplaneToMat(f64, ax - axdot * dt, pair[0], inplane - indot * dt, pair[1], null, null);
        try expectMat(finiteDifference(plus.r, minus.r, h), s.rdot.?, 1e-10);
    }
}
