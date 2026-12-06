//! `xLANEG`: the Sturm count of `L D Lᵀ - σ I` by its twisted
//! factorization, Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlaneg.f`,
//! OpenBLAS v0.3.34-794-gdbf2c24c9; modified BSD), for MRRR (#1016).
//! Indices are 0-based.

const std = @import("std");

/// `BLKLEN`: the rows between NaN checks.
const blklen = 128;

/// `DLANEG` (`dlaneg.f`): the eigenvalues of `L D Lᵀ` below `sigma`, by the
/// stationary qd transform down to the twist row `r` and the progressive one
/// up to it; `d` (`n`) is `D`, `lld` (`n - 1`) `L(i)² D(i)`. A block that
/// ends in NaN is redone with each NaN ratio taken as 1, as the reference.
/// The reference's `PIVMIN` is unused there and dropped.
pub fn laneg(comptime F: type, d: []const F, lld: []const F, sigma: F, r: usize) usize {
    const n = d.len;
    var negcnt: usize = 0;
    // `I - sigma = L D Lᵀ - sigma I = L+ D+ L+ᵀ`, rows `0 .. r`
    var t = -sigma;
    var bj: usize = 0;
    while (bj < r) : (bj += blklen) {
        const end = @min(bj + blklen, r);
        var neg1: usize = 0;
        const bsav = t;
        for (bj..end) |j| {
            const dplus = d[j] + t;
            if (dplus < 0) neg1 += 1;
            t = t / dplus * lld[j] - sigma;
        }
        if (std.math.isNan(t)) {
            neg1 = 0;
            t = bsav;
            for (bj..end) |j| {
                const dplus = d[j] + t;
                if (dplus < 0) neg1 += 1;
                var tmp = t / dplus;
                if (std.math.isNan(tmp)) tmp = 1;
                t = tmp * lld[j] - sigma;
            }
        }
        negcnt += neg1;
    }
    // `L D Lᵀ - sigma I = U- D- U-ᵀ`, rows `n - 1` down to `r`
    var p = d[n - 1] - sigma;
    var top: usize = n - 1;
    while (top > r) {
        const low = if (top - r > blklen) top - blklen else r;
        var neg2: usize = 0;
        const bsav = p;
        var j = top;
        while (j > low) {
            j -= 1;
            const dminus = lld[j] + p;
            if (dminus < 0) neg2 += 1;
            p = p / dminus * d[j] - sigma;
        }
        if (std.math.isNan(p)) {
            neg2 = 0;
            p = bsav;
            j = top;
            while (j > low) {
                j -= 1;
                const dminus = lld[j] + p;
                if (dminus < 0) neg2 += 1;
                var tmp = p / dminus;
                if (std.math.isNan(tmp)) tmp = 1;
                p = tmp * d[j] - sigma;
            }
        }
        negcnt += neg2;
        top = low;
    }
    // the twist: `gamma(r) = t + sigma + p`
    const gamma = (t + sigma) + p;
    if (gamma < 0) negcnt += 1;
    return negcnt;
}
