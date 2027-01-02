//! Direction cosine matrices (DCMs): a DCM `c` turns coordinates in a frame A
//! into coordinates in a frame B, `v_b = mxv(c, v_a)`, and its rate `cdot`
//! gives the velocities, `vdot_b = mxv(c, vdot_a) + mxv(cdot, v_a)`. Axes are
//! numbered from 1, as in a 3-2-3 sequence. The Euler sequences follow SPICE
//! `EUL2M` and `XF2EUL`, and the frame of two vectors `ZZTWOVXF` (NAIF N0067).

const rstd = @import("rstd");
const matrix = rstd.math.linalg.matrix;
const vector = rstd.math.linalg.vector;
const quaternion = rstd.math.linalg.quaternion;
const trig = rstd.math.trig;

const V3 = vector.V3;
const M3 = matrix.M3;

/// A DCM and its rate, when rates were given.
pub fn WithDot(comptime T: type) type {
    return struct { r: M3(T), rdot: ?M3(T) };
}

/// The transform from `a` to `b`: the turn about `cross(a, b)` that takes
/// the direction of `a` to that of `b`.
pub fn dcmBtwnVecs(comptime T: type, a: V3(T), b: V3(T)) M3(T) {
    // this is based on Rodrigues' formula:
    //
    //   R(theta, omega[3]) =
    //     I + skewsym(omega)*sin(theta) + (1 - cos(theta))*skewsym(omega)^2
    //
    // Since we seek the rotation between a[3] and b[3] (assume a and b are unit
    // vectors in this derivation, but need not be in the actual function
    // parameters), we can treat this as a single-axis rotation where the axis
    // omega[3] is in the direction of cross(a, b).
    //
    // Given that
    //   cross(a, b) = omega*sin(theta),
    // where theta is is the angle between the vectors, let us assume a vector
    //   v = cross(a, b).
    // Therefore,
    //   skewsym(v) = skewsym(omega)*sin(theta).
    //
    // If you "square" that, we get
    //   skewsym(v)^2 = sin^2(theta)*skewsym(omega).
    // Given the trig identity
    //   sin^2(theta) = 1 - cos^2(theta) = (1 - cos(theta))*(1 + cos(theta))
    // we can recover the final Rodrigues term:
    //
    //   skewsym(v)^2 = (1 - cos(theta))*(1 + cos(theta))*skewsym(omega)^2
    //   (skewsym(v)^2)/(1 + cos(theta)) = (1 - cos(theta))*skewsym(omega)^2
    //
    // Therefore, we get our final formulation used here:
    //   R(a[3], b[3]) = I + skewsym(v) + (skewsym(v)^2)/(1 + cos(theta))
    // where:
    //   v = cross(a, b)
    //   cos(theta) = dot(a, b)
    _, _, _, const ahat = vector.vecmaghat(T, a);
    _, _, _, const bhat = vector.vecmaghat(T, b);

    const v = vector.cross(ahat, bhat);
    const c = vector.dot(ahat, bhat);
    const skewsym = matrix.crossmat(T, v);
    const scalar = 1 / (1 + c);
    const skewsym2 = matrix.mxm(skewsym, skewsym);
    const tmp = matrix.add(matrix.eye(M3(T)), skewsym);
    return matrix.add(tmp, matrix.scale(skewsym2, scalar));
}

/// The TRIAD method (https://en.wikipedia.org/wiki/Triad_method): the DCM
/// `m` between `r0` and `r1` such that `r1 = m*r0`.
pub fn dcmBtwnStates(comptime T: type, r0: V3(T), v0: V3(T), r1: V3(T), v1: V3(T)) M3(T) {
    const h0 = vector.cross(r0, v0);
    const h1 = vector.cross(r1, v1);

    _, _, _, const r0hat = vector.vecmaghat(T, r0);
    _, _, _, const r1hat = vector.vecmaghat(T, r1);

    _, _, _, const h0hat = vector.vecmaghat(T, h0);
    _, _, _, const h1hat = vector.vecmaghat(T, h1);

    const m0 = matrix.fromCols(M3(T), .{ r0hat, h0hat, vector.cross(r0hat, h0hat) });
    const m1 = matrix.fromCols(M3(T), .{ r1hat, h1hat, vector.cross(r1hat, h1hat) });

    // m1 = m*m0
    // m1*m0^-1 = m
    // where m0^-1 = m0^T
    return matrix.mxm(m1, matrix.transpose(m0));
}

/// Given a DCM between frames A and B, and another between A and C, the
/// single-axis rotation between frames B and C: axis and angle in base frame
/// A.
pub fn dcmDiffAxisAngle(comptime T: type, c_ab: M3(T), c_ac: M3(T)) trig.TrigError!quaternion.AxisAngle(T) {
    const q_ab = quaternion.dcmToQuat(T, c_ab);
    const q_ac = quaternion.dcmToQuat(T, c_ac);
    const q_bc = quaternion.quatDiff(T, q_ab, q_ac);
    return quaternion.quatToAxisAngle(T, q_bc);
}

/// The rate of the DCM `c_a2b` for frame B turning at `omega_a` relative to
/// A, in A coordinates.
pub fn dcmDot(comptime T: type, c_a2b: M3(T), omega_a: V3(T)) M3(T) {
    const omegacross_a = matrix.crossmat(T, omega_a);
    const cdot = matrix.scale(matrix.mxm(c_a2b, omegacross_a), -1);
    return cdot;
}

pub fn axisAngleToDcm(comptime T: type, axis: V3(T), angle: T) M3(T) {
    return quaternion.quatToDcm(T, quaternion.axisAngleToQuat(T, axis, angle));
}

/// A coordinate axis.
pub const Axis = enum {
    x,
    y,
    z,

    /// The axis after `a` in the cycle x, y, z, x.
    pub fn next(a: Axis) Axis {
        return switch (a) {
            .x => .y,
            .y => .z,
            .z => .x,
        };
    }

    /// The position of `a` in a 3-vector, 0 to 2.
    pub fn index(a: Axis) usize {
        return switch (a) {
            .x => 0,
            .y => 1,
            .z => 2,
        };
    }
};

/// The DCM of a frame turned by `theta` about `axis` (SPICE `ROTATE`).
pub fn rotMat(comptime T: type, theta: T, axis: Axis) M3(T) {
    const st = @sin(theta);
    const ct = @cos(theta);

    return switch (axis) {
        .x => .{ .data = .{ .{ 1, 0, 0 }, .{ 0, ct, -st }, .{ 0, st, ct } } },
        .y => .{ .data = .{ .{ ct, 0, st }, .{ 0, 1, 0 }, .{ -st, 0, ct } } },
        .z => .{ .data = .{ .{ ct, -st, 0 }, .{ st, ct, 0 }, .{ 0, 0, 1 } } },
    };
}

/// 0 for the same axis, 1 when `b` follows `a` in the cycle x, y, z, else -1.
fn cyclicSign(comptime T: type, a: Axis, b: Axis) T {
    if (a == b) return 0;
    return if (b == a.next()) 1 else -1;
}

/// `rotMat(angle1, axisa) rotMat(angle2, axisb) rotMat(angle3, axisc)`, and
/// its rate when `anglesdot` gives the rates of the three angles.
pub fn eulerToMat(comptime T: type, angle1: T, angle2: T, angle3: T, axisa: Axis, axisb: Axis, axisc: Axis, anglesdot: ?V3(T)) WithDot(T) {
    var a1 = angle1;
    var a2 = angle2;
    var a3 = angle3;
    var dots = anglesdot;
    const ax1 = axisa;
    var ax2 = axisb;
    const ax3 = axisc;
    if (axisb == axisa or axisb == axisc) {
        if (axisb == axisa) {
            a1 += a2;
            if (dots) |*d| d[0] += d[1];
        } else {
            a3 += a2;
            if (dots) |*d| d[2] += d[1];
        }
        a2 = 0;
        if (dots) |*d| d[1] = 0;
        // this replaces the "NEXT" array
        const nextaxisa = axisa.next();
        if (axisc == nextaxisa) {
            ax2 = axisc.next();
        } else {
            ax2 = nextaxisa;
        }
    }

    const r = matrix.mxm(rotMat(T, a1, ax1), matrix.mxm(rotMat(T, a2, ax2), rotMat(T, a3, ax3)));

    // are we dealing with an angle-dot vector?  if so, return rdot as well.
    // see xf2eul.for for the derivation of all this below.
    if (dots) |d_angles| {
        // I adjusted these to be zero-based indices
        const d = cyclicSign(T, ax1, ax2);
        const sa = @sin(a1);
        const ca = @cos(a1);
        const sb = @sin(a2);
        const cb = @cos(a2);
        var u: T = undefined;
        var v: T = undefined;
        if (ax1 == ax3) {
            u = cb;
            v = d * sb;
        } else {
            u = -d * sb;
            v = cb;
        }

        const dw = matrix.mxv(matrix.fromRows(M3(T), .{ .{ -d, 0, -d * u }, .{ 0, -d * ca, -sa * v }, .{ 0, sa, -d * ca * v } }), d_angles);
        // dw is along axes ax1, ax2, and the third, of handedness d
        var domega: [3]T = undefined;
        const third = if (ax1.next() == ax2) ax2.next() else ax1.next();
        domega[ax1.index()] = d * dw[0];
        domega[ax2.index()] = d * dw[1];
        domega[third.index()] = d * dw[2];
        const drdtrt = matrix.crossmat(T, domega);
        const rdot = matrix.mxm(drdtrt, r);
        return .{ .r = r, .rdot = rdot };
    }
    return .{ .r = r, .rdot = null };
}

/// Both axes of `axisAndInplaneToMat` are the same.
pub const InplaneError = error{SameAxis};

/// The DCM whose columns are the axes of the frame with axis `ax123` along
/// `ax` and axis `in123` in the plane of `ax` and `inplane`, on the side of
/// `inplane`, so it turns coordinates in that frame into those of the
/// vectors; with its rate when `axdot` is given (`indot` defaults to zero).
pub fn axisAndInplaneToMat(comptime T: type, ax_: V3(T), ax123: Axis, inplane: V3(T), in123: Axis, axdot_: ?V3(T), indot_: ?V3(T)) InplaneError!WithDot(T) {
    // based on zztwovxf in SPICE
    if (ax123 == in123) return error.SameAxis;

    var ax = ax_;
    var axdot = axdot_;
    const indot = indot_ orelse @as(V3(T), @splat(0));

    const idx1 = ax123.index();
    const idx2 = ax123.next().index();
    const idx3 = ax123.next().next().index();

    var r: [3]V3(T) = undefined;
    var rdot: [3]V3(T) = undefined;
    if (axdot) |d| {
        _, _, _, const axhat, _, _, _, const axhatdot, _ = vector.vecmaghatdot(T, ax, d);
        rdot[idx1] = axhatdot;
        r[idx1] = axhat;
    } else {
        _, _, _, const axhat = vector.vecmaghat(T, ax);
        r[idx1] = axhat;
    }

    var ax2col: usize = undefined;
    var ncol: usize = undefined;
    if (in123 == ax123.next()) {
        ax2col = idx2;
        ncol = idx3;
    } else {
        ax2col = idx3;
        ncol = idx2;
        ax = vector.scale(T, -1, ax);
        if (axdot) |d| axdot = vector.scale(T, -1, d);
    }

    const normal = vector.cross(ax, inplane);
    var normalhat: V3(T) = undefined;
    var normalhatdot: V3(T) = undefined;
    if (axdot) |d| {
        const normaldot = vector.crossdot(T, ax, d, inplane, indot);
        _, _, _, normalhat, _, _, _, normalhatdot, _ = vector.vecmaghatdot(T, normal, normaldot);
        rdot[ncol] = normalhatdot;
    } else {
        _, _, _, normalhat = vector.vecmaghat(T, normal);
    }

    r[ncol] = normalhat;
    const ax2 = vector.cross(normalhat, ax);
    if (axdot) |d| {
        const ax2dot = vector.crossdot(T, normalhat, normalhatdot, ax, d);
        _, _, _, const ax2hat, _, _, _, const ax2hatdot, _ = vector.vecmaghatdot(T, ax2, ax2dot);
        rdot[ax2col] = ax2hatdot;
        r[ax2col] = ax2hat;
    } else {
        _, _, _, const ax2hat = vector.vecmaghat(T, ax2);
        r[ax2col] = ax2hat;
    }

    if (axdot != null) {
        return .{ .r = matrix.fromCols(M3(T), .{ r[0], r[1], r[2] }), .rdot = matrix.fromCols(M3(T), .{ rdot[0], rdot[1], rdot[2] }) };
    }
    return .{ .r = matrix.fromCols(M3(T), .{ r[0], r[1], r[2] }), .rdot = null };
}

test {
    _ = @import("_test/dcm.zig");
}
