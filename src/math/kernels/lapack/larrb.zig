//! `xLARRB`: eigenvalue approximations of `L D Lᵀ` refined by bisection,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarrb.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), for MRRR (#1018). Indices are
//! 0-based.

const std = @import("std");
const bisection = @import("laebz.zig");
const negcount = @import("laneg.zig");

/// `DLARRB` (`dlarrb.f`): eigenvalues `ifirst` to `ilast` (of `L D Lᵀ`,
/// `d` its `D`, `n`, and `lld` its `L(i)² D(i)`, `n - 1`), held at `w[i -
/// offset]` within `werr[i - offset]`, bisected until each half-width is
/// at most `max(rtol1 gap, rtol2 max(|left|, |right|))` or `2 pivmin`,
/// `gap` the smaller of its gaps `wgap` to the neighbors. An interval that
/// does not hold its eigenvalue is widened first, doubling. `wgap` is then
/// recomputed between `ifirst` and `ilast`. Sturm counts twist at `twist`
/// (`n - 1` when null or past the end); `spdiam` bounds the iterations.
/// `work` and `link` hold `n` (one per eigenvalue index).
pub fn larrb(comptime F: type, d: []const F, lld: []const F, ifirst: usize, ilast: usize, rtol1: F, rtol2: F, offset: usize, w: []F, wgap: []F, werr: []F, work: [][2]F, link: []isize, pivmin: F, spdiam: F, twist: ?usize) void {
    const n = d.len;
    if (n == 0) return;
    std.debug.assert(work.len >= ilast + 1 and link.len >= ilast + 1);
    const maxitr = bisection.iterations(F, spdiam, pivmin);
    const mnwdth = 2 * pivmin;
    const r = if (twist) |t| (if (t < n) t else n - 1) else n - 1;
    // `link[i]`: the next unconverged index, or `done1` (converged before
    // bisecting, `-1`) and `done2` (converged bisecting, `0`)
    const done1: isize = -1;
    const done2: isize = -2;

    var first = ifirst;
    var nint: usize = 0;
    var prev: ?usize = null;
    var rgap = wgap[first - offset];
    for (first..ilast + 1) |i| {
        const ii = i - offset;
        var left = w[ii] - werr[ii];
        var right = w[ii] + werr[ii];
        const lgap = rgap;
        rgap = wgap[ii];
        const gap = @min(lgap, rgap);
        // widen until `left` is below and `right` above eigenvalue `i`
        var back = werr[ii];
        while (negcount.laneg(F, d, lld, left, r) > i) {
            left -= back;
            back *= 2;
        }
        back = werr[ii];
        while (negcount.laneg(F, d, lld, right, r) < i + 1) {
            right += back;
            back *= 2;
        }
        const width = 0.5 * @abs(left - right);
        const tmp = @max(@abs(left), @abs(right));
        const cvrgd = @max(rtol1 * gap, rtol2 * tmp);
        if (width <= cvrgd or width <= mnwdth) {
            link[i] = done1;
            if (i == first and i < ilast) first = i + 1;
            if (prev) |p| if (p >= first) {
                link[p] = @intCast(i + 1);
            };
        } else {
            prev = i;
            nint += 1;
            link[i] = @intCast(i + 1);
        }
        work[i] = .{ left, right };
    }

    var iter: usize = 0;
    while (nint > 0 and iter <= maxitr) : (iter += 1) {
        prev = null;
        var i = first;
        const olnint = nint;
        for (0..olnint) |_| {
            const ii = i - offset;
            const rg = wgap[ii];
            const lg = if (ii > 0) wgap[ii - 1] else rg;
            const gap = @min(lg, rg);
            const next: usize = @intCast(link[i]);
            const left = work[i][0];
            const right = work[i][1];
            const mid = 0.5 * (left + right);
            const width = right - mid;
            const tmp = @max(@abs(left), @abs(right));
            const cvrgd = @max(rtol1 * gap, rtol2 * tmp);
            if (width <= cvrgd or width <= mnwdth or iter == maxitr) {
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
            if (negcount.laneg(F, d, lld, mid, r) <= i) work[i][0] = mid else work[i][1] = mid;
            i = next;
        }
    }

    for (ifirst..ilast + 1) |i| if (link[i] == done2) {
        const ii = i - offset;
        w[ii] = 0.5 * (work[i][0] + work[i][1]);
        werr[ii] = work[i][1] - w[ii];
    };
    for (ifirst + 1..ilast + 1) |i| {
        const ii = i - offset;
        wgap[ii - 1] = @max(0, w[ii] - werr[ii] - w[ii - 1] - werr[ii - 1]);
    }
}
