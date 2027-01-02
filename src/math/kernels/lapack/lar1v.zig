//! `xLAR1V`: an eigenvector of `L D Lᵀ - λ I` from its twisted
//! factorization, Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlar1v.f`,
//! `zlar1v.f`, OpenBLAS v0.3.34-794-gdbf2c24c9; modified BSD), for MRRR
//! (#1020). The vector is real; a complex one (`zlar1v.f`) holds it with
//! zero imaginary parts. Indices are 0-based; the loops keep the
//! reference's 1-based ones.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;

const Float = types.Float;
const isComplex = types.isComplex;

/// `DLAR1V`'s results: the twist `r`, `z`'s support `isuppz` (first and
/// last nonzero rows), `negcnt` (the eigenvalues of `L D Lᵀ` below `λ`,
/// when asked), `ztz = zᵀ z`, `mingma` the twist's pivot `γ(r)`, `nrminv
/// = 1 / sqrt(ztz)`, `resid = |mingma| nrminv` and the Rayleigh quotient
/// correction `rqcorr = mingma / ztz`.
pub fn Vector(comptime F: type) type {
    return struct { r: usize, isuppz: [2]usize, negcnt: ?usize, ztz: F, mingma: F, nrminv: F, resid: F, rqcorr: F };
}

/// `DLAR1V` (`dlar1v.f`, `zlar1v.f`): rows `b1` to `bn` of `z` (its
/// entries outside them untouched) as the eigenvector of `L D Lᵀ - λ I`
/// (`d` its `D`, `n`; `l`, `ld = L D` and `lld = L² D`, `n - 1`) from the
/// stationary and progressive transforms twisted at `r`, or where `|γ|` is
/// least in `b1 ..= bn` when `r` is null, `z[r] = 1`, entries cut to zero
/// past where they fall below `gaptol`. A NaN in either transform redoes
/// it with tiny pivots taken as `-pivmin`. `work` holds `4 n`.
pub fn lar1v(comptime T: type, b1: usize, bn: usize, lambda: Float(T), d: []const Float(T), l: []const Float(T), ld: []const Float(T), lld: []const Float(T), pivmin: Float(T), gaptol: Float(T), z: []T, wantnc: bool, twist: ?usize, work: []Float(T)) Vector(Float(T)) {
    const F = Float(T);
    const n = d.len;
    std.debug.assert(work.len >= 4 * n and bn < n and b1 <= bn);
    const eps = std.math.floatEps(F);
    // 1-based, as the reference
    const B1 = b1 + 1;
    const BN = bn + 1;
    const R1, const R2 = if (twist) |t| .{ t + 1, t + 1 } else .{ B1, BN };
    const lpl = work[0..n];
    const umn = work[n..][0..n];
    const s = work[2 * n ..][0..n];
    const p = work[3 * n ..][0..n];
    const at = struct {
        inline fn at(x: []const F, i: usize) F {
            return x[i - 1];
        }
    }.at;

    // `L D Lᵀ - λ I = L+ D+ L+ᵀ`, rows `B1` to `R2 - 1`
    s[B1 - 1] = if (B1 == 1) 0 else at(lld, B1 - 1);
    var neg1: usize = 0;
    var sv = s[B1 - 1] - lambda;
    for (B1..R1) |i| {
        const dplus = at(d, i) + sv;
        lpl[i - 1] = at(ld, i) / dplus;
        if (dplus < 0) neg1 += 1;
        s[i] = sv * lpl[i - 1] * at(l, i);
        sv = s[i] - lambda;
    }
    var sawnan1 = std.math.isNan(sv);
    if (!sawnan1) {
        for (R1..R2) |i| {
            const dplus = at(d, i) + sv;
            lpl[i - 1] = at(ld, i) / dplus;
            s[i] = sv * lpl[i - 1] * at(l, i);
            sv = s[i] - lambda;
        }
        sawnan1 = std.math.isNan(sv);
    }
    if (sawnan1) {
        neg1 = 0;
        sv = s[B1 - 1] - lambda;
        for (B1..R2) |i| {
            var dplus = at(d, i) + sv;
            if (@abs(dplus) < pivmin) dplus = -pivmin;
            lpl[i - 1] = at(ld, i) / dplus;
            if (i < R1 and dplus < 0) neg1 += 1;
            s[i] = sv * lpl[i - 1] * at(l, i);
            if (lpl[i - 1] == 0) s[i] = at(lld, i);
            sv = s[i] - lambda;
        }
    }

    // `L D Lᵀ - λ I = U- D- U-ᵀ`, rows `BN` down to `R1`
    var neg2: usize = 0;
    p[BN - 1] = at(d, BN) - lambda;
    var i = BN - 1;
    while (i >= R1) : (i -= 1) {
        const dminus = at(lld, i) + p[i];
        const tmp = at(d, i) / dminus;
        if (dminus < 0) neg2 += 1;
        umn[i - 1] = at(l, i) * tmp;
        p[i - 1] = p[i] * tmp - lambda;
    }
    const sawnan2 = std.math.isNan(p[R1 - 1]);
    if (sawnan2) {
        neg2 = 0;
        i = BN - 1;
        while (i >= R1) : (i -= 1) {
            var dminus = at(lld, i) + p[i];
            if (@abs(dminus) < pivmin) dminus = -pivmin;
            const tmp = at(d, i) / dminus;
            if (dminus < 0) neg2 += 1;
            umn[i - 1] = at(l, i) * tmp;
            p[i - 1] = p[i] * tmp - lambda;
            if (tmp == 0) p[i - 1] = at(d, i) - lambda;
        }
    }

    // the twist index: the least `|γ(i)| = |s(i) + p(i)|`
    var mingma = s[R1 - 1] + p[R1 - 1];
    if (mingma < 0) neg1 += 1;
    const negcnt: ?usize = if (wantnc) neg1 + neg2 else null;
    if (@abs(mingma) == 0) mingma = eps * s[R1 - 1];
    var R = R1;
    for (R1..R2) |k| {
        var tmp = s[k] + p[k];
        if (tmp == 0) tmp = eps * s[k];
        if (@abs(tmp) <= @abs(mingma)) {
            mingma = tmp;
            R = k + 1;
        }
    }

    // `z` out from row `R`, cut where it falls below `gaptol`
    var isuppz = [2]usize{ B1, BN };
    set(T, z, R, 1);
    var ztz: F = 1;
    const nan = sawnan1 or sawnan2;
    var k = R - 1;
    while (k >= B1) : (k -= 1) {
        const zk = if (nan and get(T, z, k + 1) == 0) -(at(ld, k + 1) / at(ld, k)) * get(T, z, k + 2) else -(lpl[k - 1] * get(T, z, k + 1));
        set(T, z, k, zk);
        if ((@abs(zk) + @abs(get(T, z, k + 1))) * @abs(at(ld, k)) < gaptol) {
            set(T, z, k, 0);
            isuppz[0] = k + 1;
            break;
        }
        ztz += zk * zk;
    }
    for (R..BN) |j| {
        const zj = if (nan and get(T, z, j) == 0) -(at(ld, j - 1) / at(ld, j)) * get(T, z, j - 1) else -(umn[j - 1] * get(T, z, j));
        set(T, z, j + 1, zj);
        if ((@abs(get(T, z, j)) + @abs(zj)) * @abs(at(ld, j)) < gaptol) {
            set(T, z, j + 1, 0);
            isuppz[1] = j;
            break;
        }
        ztz += zj * zj;
    }
    const tmp = 1 / ztz;
    const nrminv = @sqrt(tmp);
    return .{
        .r = R - 1,
        .isuppz = .{ isuppz[0] - 1, isuppz[1] - 1 },
        .negcnt = negcnt,
        .ztz = ztz,
        .mingma = mingma,
        .nrminv = nrminv,
        .resid = @abs(mingma) * nrminv,
        .rqcorr = mingma * tmp,
    };
}

/// `z(i)`'s real part, 1-based.
inline fn get(comptime T: type, z: []const T, i: usize) Float(T) {
    return if (comptime isComplex(T)) z[i - 1].re else z[i - 1];
}

/// `z(i) := v`, real, 1-based.
inline fn set(comptime T: type, z: []T, i: usize, v: Float(T)) void {
    z[i - 1] = if (comptime isComplex(T)) .{ .re = v, .im = 0 } else v;
}
