//! `xLAGS2`: the three plane rotations that make a 2 x 2 triangular pair
//! zero in the same off-diagonal position, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dlags2.f`, `zlags2.f`, OpenBLAS v0.3.34-317;
//! modified BSD). For `tgsja` (#999, #1003).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const gghrd_reduce = @import("gghrd.zig");
const auxiliary = @import("auxiliary.zig");
const bdsqr = @import("bdsqr.zig");

const lartg = auxiliary.lartg;
const lasv2 = bdsqr.lasv2;
const Float = types.Float;

/// `U`, `V` and `Q` as `(cos, sin)` pairs.
pub fn Rotations(comptime F: type) type {
    return struct { csu: F, snu: F, csv: F, snv: F, csq: F, snq: F };
}

/// `DLAGS2`: for upper triangular `A = [a1 a2; 0 a3]` and `B = [b1 b2; 0
/// b3]` (`upper`), or lower `[a1 0; a2 a3]` and `[b1 0; b2 b3]`, the
/// rotations with `Uᵀ A Q` and `Vᵀ B Q` both lower (`upper`) or both upper
/// triangular, `U = [csu snu; -snu csu]` and so on.
pub fn lags2(comptime F: type, upper: bool, a1: F, a2: F, a3: F, b1: F, b2: F, b3: F) Rotations(F) {
    var r: Rotations(F) = undefined;
    if (upper) {
        const sv = lasv2(F, a1 * b3, a2 * b1 - a1 * b2, a3 * b1);
        if (@abs(sv.csl) >= @abs(sv.snl) or @abs(sv.csr) >= @abs(sv.snr)) {
            const ua11r = sv.csl * a1;
            const ua12 = sv.csl * a2 + sv.snl * a3;
            const vb11r = sv.csr * b1;
            const vb12 = sv.csr * b2 + sv.snr * b3;
            const aua12 = @abs(sv.csl) * @abs(a2) + @abs(sv.snl) * @abs(a3);
            const avb12 = @abs(sv.csr) * @abs(b2) + @abs(sv.snr) * @abs(b3);
            const g = if (@abs(ua11r) + @abs(ua12) != 0 and aua12 / (@abs(ua11r) + @abs(ua12)) <= avb12 / (@abs(vb11r) + @abs(vb12))) lartg(F, -ua11r, ua12) else lartg(F, -vb11r, vb12);
            r = .{ .csu = sv.csl, .snu = -sv.snl, .csv = sv.csr, .snv = -sv.snr, .csq = g.c, .snq = g.s };
        } else {
            const ua21 = -sv.snl * a1;
            const ua22 = -sv.snl * a2 + sv.csl * a3;
            const vb21 = -sv.snr * b1;
            const vb22 = -sv.snr * b2 + sv.csr * b3;
            const aua22 = @abs(sv.snl) * @abs(a2) + @abs(sv.csl) * @abs(a3);
            const avb22 = @abs(sv.snr) * @abs(b2) + @abs(sv.csr) * @abs(b3);
            const g = if (@abs(ua21) + @abs(ua22) != 0 and aua22 / (@abs(ua21) + @abs(ua22)) <= avb22 / (@abs(vb21) + @abs(vb22))) lartg(F, -ua21, ua22) else lartg(F, -vb21, vb22);
            r = .{ .csu = sv.snl, .snu = sv.csl, .csv = sv.snr, .snv = sv.csr, .csq = g.c, .snq = g.s };
        }
    } else {
        const sv = lasv2(F, a1 * b3, a2 * b3 - a3 * b2, a3 * b1);
        if (@abs(sv.csr) >= @abs(sv.snr) or @abs(sv.csl) >= @abs(sv.snl)) {
            const ua21 = -sv.snr * a1 + sv.csr * a2;
            const ua22r = sv.csr * a3;
            const vb21 = -sv.snl * b1 + sv.csl * b2;
            const vb22r = sv.csl * b3;
            const aua21 = @abs(sv.snr) * @abs(a1) + @abs(sv.csr) * @abs(a2);
            const avb21 = @abs(sv.snl) * @abs(b1) + @abs(sv.csl) * @abs(b2);
            const g = if (@abs(ua21) + @abs(ua22r) != 0 and aua21 / (@abs(ua21) + @abs(ua22r)) <= avb21 / (@abs(vb21) + @abs(vb22r))) lartg(F, ua22r, ua21) else lartg(F, vb22r, vb21);
            r = .{ .csu = sv.csr, .snu = -sv.snr, .csv = sv.csl, .snv = -sv.snl, .csq = g.c, .snq = g.s };
        } else {
            const ua11 = sv.csr * a1 + sv.snr * a2;
            const ua12 = sv.snr * a3;
            const vb11 = sv.csl * b1 + sv.snl * b2;
            const vb12 = sv.snl * b3;
            const aua11 = @abs(sv.csr) * @abs(a1) + @abs(sv.snr) * @abs(a2);
            const avb11 = @abs(sv.csl) * @abs(b1) + @abs(sv.snl) * @abs(b2);
            const g = if (@abs(ua11) + @abs(ua12) != 0 and aua11 / (@abs(ua11) + @abs(ua12)) <= avb11 / (@abs(vb11) + @abs(vb12))) lartg(F, ua12, ua11) else lartg(F, vb12, vb11);
            r = .{ .csu = sv.snr, .snu = sv.csr, .csv = sv.snl, .snv = sv.csl, .csq = g.c, .snq = g.s };
        }
    }
    return r;
}

/// `lags2`'s rotations for a complex pair: real cosines, complex sines,
/// `U = [csu snu; -conj(snu) csu]` and so on.
pub fn ComplexRotations(comptime T: type) type {
    const F = Float(T);
    return struct { csu: F, snu: T, csv: F, snv: T, csq: F, snq: T };
}

/// `ZLAGS2`: `lags2` for `A` and `B` with real diagonals (`a1`, `a3`, `b1`,
/// `b3`) and complex off-diagonals (`a2`, `b2`), `zlartg`'s rotations as
/// `gghrd.givens`.
pub fn lags2Complex(comptime T: type, upper: bool, a1: Float(T), a2: T, a3: Float(T), b1: Float(T), b2: T, b3: Float(T)) ComplexRotations(T) {
    const F = Float(T);
    const abs1 = struct {
        fn f(x: T) F {
            return ops.abs1(T, x);
        }
    }.f;
    const c = struct {
        fn re(x: F) T {
            return ops.scalar(T, x);
        }
        fn rs(x: T, s: F) T {
            return ops.mulReal(T, x, s);
        }
    };
    const rot = struct {
        fn g(f: T, h: T) struct { c: F, s: T } {
            const r = gghrd_reduce.givens(T, f, h);
            return .{ .c = r.c, .s = r.s };
        }
    }.g;
    const conj = struct {
        fn f(x: T) T {
            return ops.conj(T, x);
        }
    }.f;
    const add = struct {
        fn f(x: T, y: T) T {
            return ops.add(T, x, y);
        }
    }.f;
    var out: ComplexRotations(T) = undefined;
    if (upper) {
        const bb = ops.sub(T, c.rs(a2, b1), c.rs(b2, a1));
        const fb = ops.abs(T, bb);
        const d1 = if (fb != 0) c.rs(bb, 1 / fb) else ops.one(T);
        const sv = lasv2(F, a1 * b3, fb, a3 * b1);
        if (@abs(sv.csl) >= @abs(sv.snl) or @abs(sv.csr) >= @abs(sv.snr)) {
            const ua11r = sv.csl * a1;
            const ua12 = add(c.rs(a2, sv.csl), c.rs(d1, sv.snl * a3));
            const vb11r = sv.csr * b1;
            const vb12 = add(c.rs(b2, sv.csr), c.rs(d1, sv.snr * b3));
            const aua12 = @abs(sv.csl) * abs1(a2) + @abs(sv.snl) * @abs(a3);
            const avb12 = @abs(sv.csr) * abs1(b2) + @abs(sv.snr) * @abs(b3);
            const ua_first = if (@abs(ua11r) + abs1(ua12) == 0) false else if (@abs(vb11r) + abs1(vb12) == 0) true else aua12 / (@abs(ua11r) + abs1(ua12)) <= avb12 / (@abs(vb11r) + abs1(vb12));
            const g = if (ua_first) rot(c.re(-ua11r), conj(ua12)) else rot(c.re(-vb11r), conj(vb12));
            out = .{ .csu = sv.csl, .snu = c.rs(d1, -sv.snl), .csv = sv.csr, .snv = c.rs(d1, -sv.snr), .csq = g.c, .snq = g.s };
        } else {
            const cd1 = conj(d1);
            const ua21 = c.rs(cd1, -sv.snl * a1);
            const ua22 = add(ops.mul(T, c.rs(cd1, -sv.snl), a2), c.re(sv.csl * a3));
            const vb21 = c.rs(cd1, -sv.snr * b1);
            const vb22 = add(ops.mul(T, c.rs(cd1, -sv.snr), b2), c.re(sv.csr * b3));
            const aua22 = @abs(sv.snl) * abs1(a2) + @abs(sv.csl) * @abs(a3);
            const avb22 = @abs(sv.snr) * abs1(b2) + @abs(sv.csr) * @abs(b3);
            // the reference's second test takes `ABS(VB22)`, not `ABS1`
            const ua_first = if (abs1(ua21) + abs1(ua22) == 0) false else if (abs1(vb21) + ops.abs(T, vb22) == 0) true else aua22 / (abs1(ua21) + abs1(ua22)) <= avb22 / (abs1(vb21) + abs1(vb22));
            const g = if (ua_first) rot(ops.neg(T, conj(ua21)), conj(ua22)) else rot(ops.neg(T, conj(vb21)), conj(vb22));
            out = .{ .csu = sv.snl, .snu = c.rs(d1, sv.csl), .csv = sv.snr, .snv = c.rs(d1, sv.csr), .csq = g.c, .snq = g.s };
        }
    } else {
        const cc = ops.sub(T, c.rs(a2, b3), c.rs(b2, a3));
        const fc = ops.abs(T, cc);
        const d1 = if (fc != 0) c.rs(cc, 1 / fc) else ops.one(T);
        const sv = lasv2(F, a1 * b3, fc, a3 * b1);
        if (@abs(sv.csr) >= @abs(sv.snr) or @abs(sv.csl) >= @abs(sv.snl)) {
            const ua21 = add(c.rs(d1, -sv.snr * a1), c.rs(a2, sv.csr));
            const ua22r = sv.csr * a3;
            const vb21 = add(c.rs(d1, -sv.snl * b1), c.rs(b2, sv.csl));
            const vb22r = sv.csl * b3;
            const aua21 = @abs(sv.snr) * @abs(a1) + @abs(sv.csr) * abs1(a2);
            const avb21 = @abs(sv.snl) * @abs(b1) + @abs(sv.csl) * abs1(b2);
            const ua_first = if (abs1(ua21) + @abs(ua22r) == 0) false else if (abs1(vb21) + @abs(vb22r) == 0) true else aua21 / (abs1(ua21) + @abs(ua22r)) <= avb21 / (abs1(vb21) + @abs(vb22r));
            const g = if (ua_first) rot(c.re(ua22r), ua21) else rot(c.re(vb22r), vb21);
            out = .{ .csu = sv.csr, .snu = c.rs(conj(d1), -sv.snr), .csv = sv.csl, .snv = c.rs(conj(d1), -sv.snl), .csq = g.c, .snq = g.s };
        } else {
            const cd1 = conj(d1);
            const ua11 = add(c.re(sv.csr * a1), ops.mul(T, c.rs(cd1, sv.snr), a2));
            const ua12 = c.rs(cd1, sv.snr * a3);
            const vb11 = add(c.re(sv.csl * b1), ops.mul(T, c.rs(cd1, sv.snl), b2));
            const vb12 = c.rs(cd1, sv.snl * b3);
            const aua11 = @abs(sv.csr) * @abs(a1) + @abs(sv.snr) * abs1(a2);
            const avb11 = @abs(sv.csl) * @abs(b1) + @abs(sv.snl) * abs1(b2);
            const ua_first = if (abs1(ua11) + abs1(ua12) == 0) false else if (abs1(vb11) + abs1(vb12) == 0) true else aua11 / (abs1(ua11) + abs1(ua12)) <= avb11 / (abs1(vb11) + abs1(vb12));
            const g = if (ua_first) rot(ua12, ua11) else rot(vb12, vb11);
            out = .{ .csu = sv.snr, .snu = c.rs(cd1, sv.csr), .csv = sv.snl, .snv = c.rs(cd1, sv.csl), .csq = g.c, .snq = g.s };
        }
    }
    return out;
}
