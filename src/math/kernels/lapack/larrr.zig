//! `xLARRR`: whether a symmetric tridiagonal warrants relatively accurate
//! eigenvalues, Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarrr.f`,
//! OpenBLAS v0.3.34-794-gdbf2c24c9; modified BSD), for MRRR (#1016).

const std = @import("std");

/// `RELCOND`: the bound on neighboring scaled off-diagonals' sum.
const relcond = 0.999;

/// `DLARRR` (`dlarrr.f`): true (`INFO = 0`) when `T` (`d`, `n`; `e`, `n -
/// 1`) defines its eigenvalues to high relative accuracy by the reference's
/// test: no `sqrt|d(i)|` below `sqrt(safmin / eps)`, and `|e(i)| /
/// sqrt|d(i) d(i + 1)|` plus the previous one under `relcond`. Only the
/// diagonally dominant test; the reference has no other.
pub fn larrr(comptime F: type, d: []const F, e: []const F) bool {
    const n = d.len;
    if (n == 0) return true;
    const safmin = std.math.floatMin(F);
    const eps = std.math.floatEps(F);
    const rmin = @sqrt(safmin / eps);
    var offdig: F = 0;
    var tmp = @sqrt(@abs(d[0]));
    if (tmp < rmin) return false;
    for (1..n) |i| {
        const tmp2 = @sqrt(@abs(d[i]));
        if (tmp2 < rmin) return false;
        const offdig2 = @abs(e[i - 1]) / (tmp * tmp2);
        if (offdig + offdig2 >= relcond) return false;
        tmp = tmp2;
        offdig = offdig2;
    }
    return true;
}
