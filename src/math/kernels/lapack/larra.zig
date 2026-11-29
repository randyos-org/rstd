//! `xLARRA`: the splitting points of a symmetric tridiagonal, Reference-LAPACK
//! 3.12.0 (`lapack-netlib/SRC/dlarra.f`, OpenBLAS v0.3.34-794-gdbf2c24c9;
//! modified BSD), for MRRR (#1016). Indices are 0-based.

/// `DLARRA` (`dlarra.f`): zeroes each `e(i)` (and `e2(i)`) of `T` that is
/// negligible, the blocks' count returned and `isplit[b]` one past block
/// `b`'s last row. With `spltol < 0`, `|e(i)| <= |spltol| tnrm` (an
/// absolute test); else `|e(i)| <= spltol sqrt|d(i)| sqrt|d(i + 1)|` (a
/// relative one). `d` is `n` long, `n` positive, `e` and `e2` `n - 1`,
/// `isplit` at least `n`.
pub fn larra(comptime F: type, d: []const F, e: []F, e2: []F, spltol: F, tnrm: F, isplit: []usize) usize {
    const n = d.len;
    var nsplit: usize = 0;
    if (spltol < 0) {
        const tmp1 = @abs(spltol) * tnrm;
        for (0..n - 1) |i| if (@abs(e[i]) <= tmp1) {
            e[i] = 0;
            e2[i] = 0;
            isplit[nsplit] = i + 1;
            nsplit += 1;
        };
    } else {
        for (0..n - 1) |i| if (@abs(e[i]) <= spltol * @sqrt(@abs(d[i])) * @sqrt(@abs(d[i + 1]))) {
            e[i] = 0;
            e2[i] = 0;
            isplit[nsplit] = i + 1;
            nsplit += 1;
        };
    }
    isplit[nsplit] = n;
    return nsplit + 1;
}
