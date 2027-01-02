//! Quaternions, right-handed and scalar last: `q = (x, y, z, w)` as a
//! `Vec(4, T)` with `w = cos(angle / 2)`, standing for the DCM `quatToDcm(q)`.
//! `quatToDcm(qxq(q1, q2))` is `mxm(quatToDcm(q1), quatToDcm(q2))`. The DCM
//! conversion picks the largest of the four squared components, as the Space
//! Shuttle flight software did (Shepperd, "Quaternion from Rotation Matrix",
//! Journal of Guidance and Control 1, 1978).

const std = @import("std");
const rstd = @import("rstd");
const vector = rstd.math.linalg.vector;
const matrix = rstd.math.linalg.matrix;
const trig = rstd.math.trig;

pub fn Quat(comptime T: type) type {
    return vector.Vec(4, T);
}

const V3 = vector.V3;
const M3 = matrix.M3;

/// An axis, a unit vector, and an angle in radians.
pub fn AxisAngle(comptime T: type) type {
    return struct { V3(T), T };
}

/// `vector.length`.
pub const qmag = vector.length;

pub fn qnorm(comptime T: type, q: Quat(T)) Quat(T) {
    const qmag_ = qmag(q);
    return .{ q[0] / qmag_, q[1] / qmag_, q[2] / qmag_, q[3] / qmag_ };
}

/// The unit quaternion of the DCM `c`, with `w >= 0`.
pub fn dcmToQuat(comptime T: type, c: M3(T)) Quat(T) {
    const tr = matrix.trace(c);
    const diag = matrix.diagonal(c);
    const findmax = [4]T{ diag[0], diag[1], diag[2], tr };
    const i = std.mem.findMax(T, &findmax);
    const mx = findmax[i];
    const twoqmx = @sqrt(1 + 2 * mx - tr);

    // c map, as `c[k]` of the column-major elements:
    // 0 3 6
    // 1 4 7
    // 2 5 8
    const m = c.data;

    const c3p1 = (m[1][0] + m[0][1]) / twoqmx; // c12 + c21
    const c2p6 = (m[0][2] + m[2][0]) / twoqmx; // c31 + c13
    const c7p5 = (m[2][1] + m[1][2]) / twoqmx; // c23 + c32
    const c3m1 = (m[1][0] - m[0][1]) / twoqmx; // c12 - c21
    const c2m6 = (m[0][2] - m[2][0]) / twoqmx; // c31 - c13
    const c7m5 = (m[2][1] - m[1][2]) / twoqmx; // c23 - c32

    const twoq: Quat(T) = switch (i) {
        0 => .{ twoqmx, c3p1, c2p6, c7m5 },
        1 => .{ c3p1, twoqmx, c7p5, c2m6 },
        2 => .{ c2p6, c7p5, twoqmx, c3m1 },
        else => .{ c7m5, c2m6, c3m1, twoqmx },
    };

    var two: T = 2;
    if (twoq[3] < 0) two = -2;

    return qnorm(T, .{ twoq[0] / two, twoq[1] / two, twoq[2] / two, twoq[3] / two });
}

pub fn quatToDcm(comptime T: type, q: Quat(T)) M3(T) {
    const c00 = 1 - 2 * (q[2] * q[2] + q[1] * q[1]);
    const c10 = 2 * (q[1] * q[0] - q[3] * q[2]);
    const c20 = 2 * (q[2] * q[0] + q[3] * q[1]);

    const c01 = 2 * (q[1] * q[0] + q[3] * q[2]);
    const c11 = 1 - 2 * (q[2] * q[2] + q[0] * q[0]);
    const c21 = 2 * (q[2] * q[1] - q[3] * q[0]);

    const c02 = 2 * (q[2] * q[0] - q[3] * q[1]);
    const c12 = 2 * (q[2] * q[1] + q[3] * q[0]);
    const c22 = 1 - 2 * (q[1] * q[1] + q[0] * q[0]);
    return .{ .data = .{ .{ c00, c10, c20 }, .{ c01, c11, c21 }, .{ c02, c12, c22 } } };
}

pub fn qconj(comptime T: type, q: Quat(T)) Quat(T) {
    return .{ -q[0], -q[1], -q[2], q[3] };
}

/// The product, normalized.
pub fn qxq(comptime T: type, q1: Quat(T), q2: Quat(T)) Quat(T) {
    const q33 = q1[3] * q2[3] - (q1[0] * q2[0] + q1[1] * q2[1] + q1[2] * q2[2]);
    const q30 = q1[3] * q2[0] + q2[3] * q1[0] - (q1[1] * q2[2] - q1[2] * q2[1]);
    const q31 = q1[3] * q2[1] + q2[3] * q1[1] - (q1[2] * q2[0] - q1[0] * q2[2]);
    const q32 = q1[3] * q2[2] + q2[3] * q1[2] - (q1[0] * q2[1] - q1[1] * q2[0]);
    return qnorm(T, .{ q30, q31, q32, q33 });
}

/// Given a quaternion between frames A and B, and another between A and C,
/// the quaternion between frames B and C, in A.
pub fn quatDiff(comptime T: type, q_ab: Quat(T), q_ac: Quat(T)) Quat(T) {
    return qxq(T, qconj(T, q_ab), q_ac);
}

/// The axis and angle in the base frame of `q`; the axis is zero when the
/// angle is.
pub fn quatToAxisAngle(comptime T: type, q: Quat(T)) trig.TrigError!AxisAngle(T) {
    const st = @sqrt(1 - q[3] * q[3]);
    const hat = vector.hat(T, st, .{ q[0], q[1], q[2] });
    return .{ hat, 2 * try trig.arccos(q[3]) };
}

/// The quaternion of a turn by `angle` radians about `axis`, which need not
/// be a unit vector.
pub fn axisAngleToQuat(comptime T: type, axis: V3(T), angle: T) Quat(T) {
    const halfangle = angle / 2;
    _, _, _, const hat = vector.vecmaghat(T, axis);
    const st = @sin(halfangle);
    const ct = @cos(halfangle);
    const v = vector.scale(T, st, hat);
    return qnorm(T, .{ v[0], v[1], v[2], ct });
}

test {
    _ = @import("_test/quaternion.zig");
}
