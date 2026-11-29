//! `xLAE2` and `xLAEV2`: the eigenvalues, and the eigenvector, of a 2 x 2
//! symmetric matrix, Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlae2.f`,
//! `dlaev2.f`, OpenBLAS v0.3.34-794-gdbf2c24c9; modified BSD), for `stemr`
//! (#1022).

const std = @import("std");

/// `[[a, b], [b, c]]`'s eigenvalues, `|rt1| >= |rt2|`.
pub fn Eigenvalues(comptime F: type) type {
    return struct { rt1: F, rt2: F };
}

/// `DLAE2` (`dlae2.f`): `rt1` the eigenvalue of larger magnitude, `rt2` the
/// other, the smaller one computed from the larger to keep its accuracy.
pub fn lae2(comptime F: type, a: F, b: F, c: F) Eigenvalues(F) {
    return roots(F, a, b, c).e;
}

/// `[[a, b], [b, c]]`'s eigenvalues and `(cs1, sn1)`, the unit eigenvector
/// for `rt1`: `[cs1 sn1; -sn1 cs1]` diagonalizes it.
pub fn Eigensystem(comptime F: type) type {
    return struct { rt1: F, rt2: F, cs1: F, sn1: F };
}

/// `DLAEV2` (`dlaev2.f`): `lae2`'s eigenvalues and `rt1`'s eigenvector.
pub fn laev2(comptime F: type, a: F, b: F, c: F) Eigensystem(F) {
    const r = roots(F, a, b, c);
    const df = a - c;
    const tb = b + b;
    const ab = @abs(tb);
    // the eigenvector
    const cs, const sgn2: i2 = if (df >= 0) .{ df + r.rt, 1 } else .{ df - r.rt, -1 };
    var cs1: F = undefined;
    var sn1: F = undefined;
    if (@abs(cs) > ab) {
        const ct = -tb / cs;
        sn1 = 1 / @sqrt(1 + ct * ct);
        cs1 = ct * sn1;
    } else if (ab == 0) {
        cs1 = 1;
        sn1 = 0;
    } else {
        const tn = -cs / tb;
        cs1 = 1 / @sqrt(1 + tn * tn);
        sn1 = tn * cs1;
    }
    if (r.sgn1 == sgn2) {
        const tn = cs1;
        cs1 = -sn1;
        sn1 = tn;
    }
    return .{ .rt1 = r.e.rt1, .rt2 = r.e.rt2, .cs1 = cs1, .sn1 = sn1 };
}

/// The two routines' shared eigenvalues, with `RT` and `SGN1`.
fn roots(comptime F: type, a: F, b: F, c: F) struct { e: Eigenvalues(F), rt: F, sgn1: i2 } {
    const sm = a + c;
    const df = a - c;
    const adf = @abs(df);
    const tb = b + b;
    const ab = @abs(tb);
    const acmx, const acmn = if (@abs(a) > @abs(c)) .{ a, c } else .{ c, a };
    const rt = if (adf > ab) adf * @sqrt(1 + (ab / adf) * (ab / adf)) else if (adf < ab) ab * @sqrt(1 + (adf / ab) * (adf / ab)) else ab * @sqrt(@as(F, 2));
    if (sm < 0) {
        const rt1 = 0.5 * (sm - rt);
        return .{ .e = .{ .rt1 = rt1, .rt2 = (acmx / rt1) * acmn - (b / rt1) * b }, .rt = rt, .sgn1 = -1 };
    } else if (sm > 0) {
        const rt1 = 0.5 * (sm + rt);
        return .{ .e = .{ .rt1 = rt1, .rt2 = (acmx / rt1) * acmn - (b / rt1) * b }, .rt = rt, .sgn1 = 1 };
    }
    return .{ .e = .{ .rt1 = 0.5 * rt, .rt2 = -0.5 * rt }, .rt = rt, .sgn1 = 1 };
}
