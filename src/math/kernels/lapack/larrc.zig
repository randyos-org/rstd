//! `xLARRC`: the eigenvalues of a symmetric tridiagonal, or of its `L D
//! Lᵀ` factorization, in an interval, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dlarrc.f`, OpenBLAS v0.3.34-794-gdbf2c24c9; modified
//! BSD), for MRRR (#1016).

/// `JOBT`: `T` itself (`'T'`: `d` its diagonal, `e` its off-diagonal) or its
/// factorization (`'L'`: `d` is `D`, `e` is `L`'s subdiagonal).
pub const Matrix = enum { tridiagonal, factored };

/// `DLARRC`'s counts: `left` eigenvalues at most `vl` (`LCNT`), `right` at
/// most `vu` (`RCNT`), `count = right - left` in `(vl, vu]` (`EIGCNT`).
pub const Counts = struct { count: usize, left: usize, right: usize };

/// `DLARRC` (`dlarrc.f`): the Sturm counts at `vl` and `vu`, `d` `n` long
/// and `e` `n - 1`. The reference's `PIVMIN` is unused there and dropped.
pub fn larrc(comptime F: type, jobt: Matrix, vl: F, vu: F, d: []const F, e: []const F) Counts {
    const n = d.len;
    var lcnt: usize = 0;
    var rcnt: usize = 0;
    if (n == 0) return .{ .count = 0, .left = 0, .right = 0 };
    switch (jobt) {
        .tridiagonal => {
            var lpivot = d[0] - vl;
            var rpivot = d[0] - vu;
            if (lpivot <= 0) lcnt += 1;
            if (rpivot <= 0) rcnt += 1;
            for (0..n - 1) |i| {
                const tmp = e[i] * e[i];
                lpivot = (d[i + 1] - vl) - tmp / lpivot;
                rpivot = (d[i + 1] - vu) - tmp / rpivot;
                if (lpivot <= 0) lcnt += 1;
                if (rpivot <= 0) rcnt += 1;
            }
        },
        .factored => {
            // the stationary qd transform, `L D Lᵀ - σ I = L+ D+ L+ᵀ`
            var sl = -vl;
            var su = -vu;
            for (0..n - 1) |i| {
                const lpivot = d[i] + sl;
                const rpivot = d[i] + su;
                if (lpivot <= 0) lcnt += 1;
                if (rpivot <= 0) rcnt += 1;
                const tmp = e[i] * d[i] * e[i];
                const ltmp = tmp / lpivot;
                sl = if (ltmp == 0) tmp - vl else sl * ltmp - vl;
                const rtmp = tmp / rpivot;
                su = if (rtmp == 0) tmp - vu else su * rtmp - vu;
            }
            if (d[n - 1] + sl <= 0) lcnt += 1;
            if (d[n - 1] + su <= 0) rcnt += 1;
        },
    }
    return .{ .count = rcnt - lcnt, .left = lcnt, .right = rcnt };
}
