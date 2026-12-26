//! `xLARRJ`: eigenvalue approximations of a symmetric tridiagonal refined
//! by bisection, Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarrj.f`,
//! OpenBLAS v0.3.34-794-gdbf2c24c9; modified BSD), for MRRR (#1018).
//! Indices are 0-based.

const std = @import("std");
const bisection = @import("laebz.zig");

/// `DLARRJ` (`dlarrj.f`): eigenvalues `ifirst` to `ilast` of `T` (`d`,
/// `n`; squared off-diagonal `e2`, `n - 1`), held at `w[i - offset]`
/// within `werr[i - offset]`, bisected until each half-width is below
/// `rtol max(|left|, |right|)`; an interval that does not hold its
/// eigenvalue is widened first, doubling. `spdiam` and `pivmin` bound the
/// iterations. `work` and `link` hold `n` (one per eigenvalue index).
pub fn larrj(comptime F: type, d: []const F, e2: []const F, ifirst: usize, ilast: usize, rtol: F, offset: usize, w: []F, werr: []F, work: [][2]F, link: []isize, pivmin: F, spdiam: F) void {
    const n = d.len;
    if (n == 0) return;
    std.debug.assert(work.len >= ilast + 1 and link.len >= ilast + 1);
    const maxitr = bisection.iterations(F, spdiam, pivmin);
    // `link[i]`: the next unconverged index, or `done1` (converged before
    // bisecting, `-1`) and `done2` (converged bisecting, `0`)
    const done1: isize = -1;
    const done2: isize = -2;

    var first = ifirst;
    const last = ilast;
    var nint: usize = 0;
    var prev: ?usize = null;
    for (first..last + 1) |i| {
        const ii = i - offset;
        var left = w[ii] - werr[ii];
        const mid = w[ii];
        var right = w[ii] + werr[ii];
        const width = right - mid;
        const tmp = @max(@abs(left), @abs(right));
        if (width < rtol * tmp) {
            link[i] = done1;
            if (i == first and i < last) first = i + 1;
            if (prev) |p| if (p >= first) {
                link[p] = @intCast(i + 1);
            };
        } else {
            prev = i;
            // widen until `left` is below and `right` above eigenvalue `i`
            var fac: F = 1;
            while (count(F, d, e2, left) > i) {
                left -= werr[ii] * fac;
                fac *= 2;
            }
            fac = 1;
            while (count(F, d, e2, right) < i + 1) {
                right += werr[ii] * fac;
                fac *= 2;
            }
            nint += 1;
            link[i] = @intCast(i + 1);
        }
        work[i] = .{ left, right };
    }

    const savi1 = first;
    var iter: usize = 0;
    while (nint > 0 and iter <= maxitr) : (iter += 1) {
        prev = null;
        var i = first;
        const olnint = nint;
        for (0..olnint) |_| {
            const next: usize = @intCast(link[i]);
            const left = work[i][0];
            const right = work[i][1];
            const mid = 0.5 * (left + right);
            const width = right - mid;
            const tmp = @max(@abs(left), @abs(right));
            if (width < rtol * tmp or iter == maxitr) {
                nint -= 1;
                link[i] = done2;
                if (first == i) {
                    first = next;
                } else if (prev) |p| if (p >= first) {
                    link[p] = @intCast(next);
                };
                i = next;
                continue;
            }
            prev = i;
            if (count(F, d, e2, mid) <= i) work[i][0] = mid else work[i][1] = mid;
            i = next;
        }
    }

    for (savi1..ilast + 1) |i| if (link[i] == done2) {
        const ii = i - offset;
        w[ii] = 0.5 * (work[i][0] + work[i][1]);
        werr[ii] = work[i][1] - w[ii];
    };
}

/// The eigenvalues of `T` below `s`: the negative pivots of `T - s I`, as
/// `dlarrj.f` counts them (no `pivmin` guard).
fn count(comptime F: type, d: []const F, e2: []const F, s: F) usize {
    var cnt: usize = 0;
    var dplus = d[0] - s;
    if (dplus < 0) cnt += 1;
    for (1..d.len) |j| {
        dplus = d[j] - s - e2[j - 1] / dplus;
        if (dplus < 0) cnt += 1;
    }
    return cnt;
}
