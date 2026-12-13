//! `xLARRK`: one eigenvalue of a symmetric tridiagonal by bisection,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarrk.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), for MRRR (#1016). Indices are
//! 0-based.

const std = @import("std");
const bisection = @import("laebz.zig");

/// `FUDGE`: how far the Gershgorin bounds are widened.
const fudge = 2;

/// `DLARRK`'s eigenvalue `w` within `werr`; `converged` false is the
/// reference's `INFO = -1`, the interval wider than asked after `ITMAX`
/// steps.
pub fn Eigenvalue(comptime F: type) type {
    return struct { w: F, werr: F, converged: bool };
}

/// `DLARRK` (`dlarrk.f`): eigenvalue `iw` (0-based, ascending) of `T`, `d`
/// its diagonal (`n`) and `e2` its squared off-diagonal (`n - 1`), in the
/// Gershgorin interval `[gl, gu]`, to `max(2 fudge pivmin, pivmin, reltol
/// max(|left|, |right|))`; pivots below `pivmin` in magnitude count as
/// `-pivmin`. `n` is positive.
pub fn larrk(comptime F: type, iw: usize, gl: F, gu: F, d: []const F, e2: []const F, pivmin: F, reltol: F) Eigenvalue(F) {
    const n = d.len;
    const eps = std.math.floatEps(F);
    const tnorm = @max(@abs(gl), @abs(gu));
    const atoli = fudge * 2 * pivmin;
    const itmax = bisection.iterations(F, tnorm, pivmin);
    const nf: F = @floatFromInt(n);
    var left = gl - fudge * tnorm * eps * nf - fudge * 2 * pivmin;
    var right = gu + fudge * tnorm * eps * nf + fudge * 2 * pivmin;
    var it: usize = 0;
    const converged = while (true) {
        const width = @abs(right - left);
        const big = @max(@abs(right), @abs(left));
        if (width < @max(atoli, pivmin, reltol * big)) break true;
        if (it > itmax) break false;
        it += 1;
        const mid = 0.5 * (left + right);
        var negcnt: usize = 0;
        var tmp = d[0] - mid;
        if (@abs(tmp) < pivmin) tmp = -pivmin;
        if (tmp <= 0) negcnt += 1;
        for (1..n) |i| {
            tmp = d[i] - e2[i - 1] / tmp - mid;
            if (@abs(tmp) < pivmin) tmp = -pivmin;
            if (tmp <= 0) negcnt += 1;
        }
        if (negcnt > iw) right = mid else left = mid;
    };
    return .{ .w = 0.5 * (left + right), .werr = 0.5 * @abs(right - left), .converged = converged };
}
