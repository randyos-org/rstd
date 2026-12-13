//! `xLARRF`: a child representation for an eigenvalue cluster,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarrf.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), for MRRR (#1020). Indices are
//! 0-based.

const std = @import("std");

/// `KTRYMAX`: the widenings of the shifts tried before the best seen is forced.
const ktrymax = 1;
/// `MAXGROWTH1`: the pivot growth accepted at once, in units of `spdiam`.
const maxgrowth1 = 8;
/// `MAXGROWTH2`: the growth accepted through the cluster's eigenvector
/// estimate (`TRYRRR1`).
const maxgrowth2 = 8;

/// `DLARRF` (`dlarrf.f`): `L+ D+ L+ᵀ = L D Lᵀ - σ I` (`d` its `D`, `n`;
/// `l` and `ld = L D`, `n - 1`) for the cluster `w[clstrt] ..= w[clend]`
/// (with `werr` and the gaps `wgap`; `clgapl` and `clgapr` the gaps
/// around it), `σ` just outside its left or right end: the side whose
/// pivots grow least, within `maxgrowth1 spdiam`, or where the cluster's
/// eigenvector bounds the growth (`maxgrowth2`), else after widening the
/// shifts `ktrymax` times, the least growth seen if under `fail spdiam`.
/// Returns `σ` and `D+` in `dplus` (`n`), `L+` in `lplus` (`n - 1`);
/// `NoRepresentation` (`INFO = 1`) when none was good enough. `work` holds
/// `2 n`.
pub fn larrf(comptime F: type, d: []const F, l: []const F, ld: []const F, clstrt: usize, clend: usize, w: []const F, wgap: []const F, werr: []const F, spdiam: F, clgapl: F, clgapr: F, pivmin: F, dplus: []F, lplus: []F, work: []F) error{NoRepresentation}!F {
    const n = d.len;
    std.debug.assert(n > 0 and work.len >= 2 * n and clend > clstrt);
    const fact: F = 1 << ktrymax;
    const eps = std.math.floatEps(F);
    const nofail = false;
    var forcer = false;
    const clwdth = @abs(w[clend] - w[clstrt]) + werr[clend] + werr[clstrt];
    const avgap = clwdth / @as(F, @floatFromInt(clend - clstrt));
    const mingap = @min(clgapl, clgapr);
    var lsigma = @min(w[clstrt], w[clend]) - werr[clstrt];
    var rsigma = @max(w[clstrt], w[clend]) + werr[clend];
    lsigma -= @abs(lsigma) * 4 * eps;
    rsigma += @abs(rsigma) * 4 * eps;
    const ldmax = 0.25 * mingap + 2 * pivmin;
    const rdmax = 0.25 * mingap + 2 * pivmin;
    var ldelta = @max(avgap, wgap[clstrt]) / fact;
    var rdelta = @max(avgap, wgap[clend - 1]) / fact;
    var smlgrowth = 1 / std.math.floatMin(F);
    const nm1: F = @floatFromInt(n - 1);
    const fail = nm1 * mingap / (spdiam * eps);
    const fail2 = nm1 * mingap / (spdiam * @sqrt(eps));
    var bestshift = lsigma;
    var ktry: usize = 0;
    const growthbound = maxgrowth1 * spdiam;
    // the right shift's `D+` and `L+`
    const rd = work[0..n];
    const rl = work[n..][0..n];

    while (true) {
        ldelta = @min(ldmax, ldelta);
        rdelta = @min(rdmax, rdelta);
        const max1, const sawnan1 = shifted(F, d, l, ld, lsigma, pivmin, dplus, lplus);
        if (forcer or (max1 <= growthbound and !sawnan1)) return lsigma;
        const max2, const sawnan2 = shifted(F, d, l, ld, rsigma, pivmin, rd, rl);
        if (forcer or (max2 <= growthbound and !sawnan2)) {
            @memcpy(dplus[0..n], rd);
            @memcpy(lplus[0 .. n - 1], rl[0 .. n - 1]);
            return rsigma;
        }
        if (!(sawnan1 and sawnan2)) {
            var indx: u2 = 0;
            if (!sawnan1) {
                indx = 1;
                if (max1 <= smlgrowth) {
                    smlgrowth = max1;
                    bestshift = lsigma;
                }
            }
            if (!sawnan2) {
                if (sawnan1 or max2 <= max1) indx = 2;
                if (max2 <= smlgrowth) {
                    smlgrowth = max2;
                    bestshift = rsigma;
                }
            }
            // `TRYRRR1`: a tight cluster whose eigenvector bounds the growth
            const dorrr1 = clwdth < mingap / 128 and @min(max1, max2) < fail2 and !sawnan1 and !sawnan2;
            if (dorrr1) {
                // the reference reads the right shift's `L+` for the left one here
                const pd, const pl = if (indx == 1) .{ dplus, rl } else .{ rd, lplus };
                var tmp = @abs(pd[n - 1]);
                var znm2: F = 1;
                var prod: F = 1;
                var oldp: F = 1;
                var i = n - 1;
                while (i > 0) {
                    i -= 1;
                    prod = if (prod <= eps) ((pd[i + 1] * pl[i + 1]) / (pd[i] * pl[i])) * oldp else prod * @abs(pl[i]);
                    oldp = prod;
                    znm2 += prod * prod;
                    tmp = @max(tmp, @abs(pd[i] * prod));
                }
                const rrr = tmp / (spdiam * @sqrt(znm2));
                if (rrr <= maxgrowth2) {
                    if (indx == 1) return lsigma;
                    @memcpy(dplus[0..n], rd);
                    @memcpy(lplus[0 .. n - 1], rl[0 .. n - 1]);
                    return rsigma;
                }
            }
        }
        if (ktry < ktrymax) {
            lsigma = @max(lsigma - ldelta, lsigma - ldmax);
            rsigma = @min(rsigma + rdelta, rsigma + rdmax);
            ldelta *= 2;
            rdelta *= 2;
            ktry += 1;
        } else if (smlgrowth < fail * spdiam or nofail) {
            lsigma = bestshift;
            rsigma = bestshift;
            forcer = true;
        } else return error.NoRepresentation;
    }
}

/// `L D Lᵀ - σ I`'s `D+` and `L+`, pivots under `pivmin` taken as
/// `-pivmin`; the largest `|D+|`, and whether a pivot was tiny or NaN.
fn shifted(comptime F: type, d: []const F, l: []const F, ld: []const F, sigma: F, pivmin: F, dp: []F, lp: []F) struct { F, bool } {
    const n = d.len;
    var sawnan = false;
    var s = -sigma;
    dp[0] = d[0] + s;
    if (@abs(dp[0]) < pivmin) {
        dp[0] = -pivmin;
        sawnan = true;
    }
    var mx = @abs(dp[0]);
    for (0..n - 1) |i| {
        lp[i] = ld[i] / dp[i];
        s = s * lp[i] * l[i] - sigma;
        dp[i + 1] = d[i + 1] + s;
        if (@abs(dp[i + 1]) < pivmin) {
            dp[i + 1] = -pivmin;
            sawnan = true;
        }
        mx = @max(mx, @abs(dp[i + 1]));
    }
    return .{ mx, sawnan or std.math.isNan(mx) };
}
