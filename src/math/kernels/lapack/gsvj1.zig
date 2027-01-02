//! `xGSVJ1`: one-sided Jacobi sweeps over the off-diagonal block of a
//! column split, for `gesvj`, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dgsvj1.f`, OpenBLAS v0.3.34-794-gdbf2c24c9;
//! modified BSD), over `jacobi_pair.zig` (#1024); complex as `zgsvj1.f`
//! (#1027). Indices are 0-based; the loops keep the reference's 1-based
//! ones.

const std = @import("std");
const rstd = @import("rstd");
const ops = @import("ops.zig");
const jacobi = @import("jacobi_pair.zig");
const sweeps0 = @import("gsvj0.zig");
const types = rstd.math.kernels.blas.types;

const Io = std.Io;
const Float = types.Float;
const RotationJob = sweeps0.RotationJob;

/// `ROWSKIP`'s bound, as `gsvj0`'s.
const rowskip_max = 5;

/// `DGSVJ1` (`dgsvj1.f`): `gsvj0`'s sweeps, but only between the first
/// `n1` columns of `A diag(d)` and the rest (`A`'s first `n1` columns
/// assumed orthogonal among themselves, and the rest likewise), until the
/// cosines across are under `tol` (`tol > eps`); then the columns sorted
/// by `sva`, descending. Returns whether it converged. `work` holds `m`.
pub fn gsvj1(comptime T: type, io: Io, jobv: RotationJob, m: usize, n: usize, n1: usize, a: []T, lda: usize, d: []T, sva: []Float(T), mv: usize, v: []T, ldv: usize, eps: Float(T), sfmin: Float(T), tol: Float(T), nsweep: usize, work: []T) ops.Error!bool {
    const F = Float(T);
    std.debug.assert(n <= m and n1 <= n and tol > eps and work.len >= m);
    if (n == 0) return true;
    const mvl: usize = switch (jobv) {
        .none => 0,
        .compute => n,
        .apply => mv,
    };
    const s = jacobi.Pair(T).init(io, m, a, lda, d, sva, if (jobv == .none) null else v, ldv, mvl, work, eps, sfmin, tol);
    const emptsw = n1 * (n - n1);
    const kbl: usize = @min(sweeps0.kbl_max, n);
    const nblr = (n1 + kbl - 1) / kbl;
    const nblc = (n - n1 + kbl - 1) / kbl;
    const blskip = kbl * kbl + 1;
    const rowskip: usize = @min(rowskip_max, kbl);
    var swband: usize = 0;

    var converged = false;
    for (1..nsweep + 1) |i| {
        var c: jacobi.Counters(F) = .{};
        for (1..nblr + 1) |ibr| {
            const igl = (ibr - 1) * kbl + 1;
            for (1..nblc + 1) |jbc| {
                const jgl = n1 + (jbc - 1) * kbl + 1;
                if (try s.offBlock(&c, i <= swband, rowskip, blskip, igl, @min(igl + kbl - 1, n1), jgl, @min(jgl + kbl - 1, n))) break;
            }
            for (igl..@min(igl + kbl - 1, n) + 1) |p| sva[p - 1] = @abs(sva[p - 1]);
        }
        if (s.sweepDone(c, i, n, &swband, emptsw, @floatFromInt(n))) {
            converged = true;
            break;
        }
    }
    try s.sortColumns(n);
    return converged;
}
