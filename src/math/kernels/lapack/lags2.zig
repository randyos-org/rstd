//! `xLAGS2`: the three plane rotations that make a 2 x 2 triangular pair
//! zero in the same off-diagonal position, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dlags2.f`, OpenBLAS v0.3.34-317; modified BSD). For
//! `tgsja` (#999).

const std = @import("std");
const auxiliary = @import("auxiliary.zig");
const bdsqr = @import("bdsqr.zig");

const lartg = auxiliary.lartg;
const lasv2 = bdsqr.lasv2;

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
