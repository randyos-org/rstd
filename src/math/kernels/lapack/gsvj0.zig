//! `xGSVJ0`: the pivoted one-sided Jacobi sweeps of `gesvj`,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dgsvj0.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), over `jacobi_pair.zig` (#1024);
//! complex as `zgsvj0.f` (#1027). Indices are 0-based; the loops keep the reference's 1-based ones.

const std = @import("std");
const rstd = @import("rstd");
const ops = @import("ops.zig");
const blas = @import("blas_calls.zig");
const jacobi = @import("jacobi_pair.zig");
const types = rstd.math.kernels.blas.types;

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;

/// The block columns' width (`KBL`, at most 8), the rows skipped per
/// pivot (`ROWSKIP`) and the look-ahead (`LKAHEAD`), as the reference.
pub const kbl_max = 8;
const rowskip_max = 5;
const lkahead = 1;

/// `JOBV`: no `V`; accumulate the rotations into `V` (`n x n`, `'V'`);
/// apply them to `V` (`mv x n`, `'A'`).
pub const RotationJob = enum { none, compute, apply };

/// `DGSVJ0` (`dgsvj0.f`): up to `nsweep` sweeps of pivoted Jacobi rotations
/// over the `m x n` (`n <= m`) `A diag(d)`, `sva` its columns' norms,
/// in blocks of `kbl` columns, each rotation also applied to `V`'s `mv`
/// (`.apply`) or `n` (`.compute`) rows, until the columns' cosines are
/// under `tol` (`tol > eps`) or a sweep rotates nothing; then the columns
/// sorted by `sva`, descending. Returns whether it converged (`INFO = 0`;
/// else the reference's `NSWEEP - 1`). `work` holds `m`.
pub fn gsvj0(comptime T: type, io: Io, jobv: RotationJob, m: usize, n: usize, a: []T, lda: usize, d: []T, sva: []Float(T), mv: usize, v: []T, ldv: usize, eps: Float(T), sfmin: Float(T), tol: Float(T), nsweep: usize, work: []T) ops.Error!bool {
    std.debug.assert(n <= m and tol > eps and work.len >= m);
    if (n == 0) return true;
    const mvl: usize = switch (jobv) {
        .none => 0,
        .compute => n,
        .apply => mv,
    };
    const s = jacobi.Pair(T).init(io, m, a, lda, d, sva, if (jobv == .none) null else v, ldv, mvl, work, eps, sfmin, tol);
    const kbl: usize = @min(kbl_max, n);
    // `zgsvj0.f`'s `BLSKIP` is `KBL**2`, `dgsvj0.f`'s one more
    const blskip = if (comptime isComplex(T)) kbl * kbl else kbl * kbl + 1;
    const out = try sweepAll(T, s, n, nsweep, .{ .swband = 0, .blskip = blskip, .conv = @floatFromInt(n) });
    try s.sortColumns(n);
    return out.converged;
}

/// How `dgsvj0.f` and `dgesvj.f` set their sweeps apart: the first
/// `SWBAND`, `BLSKIP` and the factor of `TOL` in the convergence test
/// (`n` and `sqrt(n)`).
pub fn Settings(comptime F: type) type {
    return struct { swband: usize, blskip: usize, conv: F };
}

/// The sweeps' end: converged, the sweeps run and the last one's largest
/// cosine and sine (`dgesvj.f`'s `WORK(4)` to `WORK(6)`).
pub fn Outcome(comptime F: type) type {
    return struct { converged: bool, sweeps: usize, mxaapq: F, mxsinj: F };
}

/// `dgsvj0.f`'s and `dgesvj.f`'s loop over the sweeps: the diagonal blocks
/// with their look-ahead, then the off-diagonal ones, `kbl` wide.
pub fn sweepAll(comptime T: type, s: jacobi.Pair(T), n: usize, nsweep: usize, set: Settings(Float(T))) ops.Error!Outcome(Float(T)) {
    const F = Float(T);
    const S = jacobi.Pair(T);
    const sva = s.sva;
    const tol = s.tol;
    const emptsw = (n / 2) * (n - 1 + n % 2);
    const kbl: usize = @min(kbl_max, n);
    const nbl = (n + kbl - 1) / kbl;
    const blskip = set.blskip;
    const rowskip: usize = @min(rowskip_max, kbl);
    var swband = set.swband;
    var c: jacobi.Counters(F) = .{};
    var i: usize = 1;
    while (i <= nsweep) : (i += 1) {
        c = .{};
        const skipping = i <= swband;
        for (1..nbl + 1) |ibr| {
            // the diagonal block and the one past it
            var igl = (ibr - 1) * kbl + 1;
            for (0..@as(usize, @min(lkahead, nbl - ibr)) + 1) |ir1| {
                igl += ir1 * kbl;
                for (igl..@min(igl + kbl - 1, n - 1) + 1) |p| {
                    // the largest remaining norm to the front
                    const q0 = blas.iamax(F, n - p + 1, sva[p - 1 ..].ptr, 1) + p;
                    if (p != q0) try s.swapCols(p - 1, q0 - 1);
                    if (ir1 == 0) sva[p - 1] = s.colNorm(p - 1, sva[p - 1]);
                    var aapp = sva[p - 1];
                    if (aapp > 0) {
                        c.pskipped = 0;
                        for (p + 1..@min(igl + kbl - 1, n) + 1) |q| {
                            const aaqq = sva[q - 1];
                            if (aaqq > 0) {
                                const cos = try s.cosine(p - 1, q - 1, aapp, aaqq, false);
                                c.mxaapq = @max(c.mxaapq, S.mag(cos.aapq));
                                if (S.mag(cos.aapq) > tol) {
                                    if (ir1 == 0) {
                                        c.notrot = 0;
                                        c.pskipped = 0;
                                        c.iswrot += 1;
                                    }
                                    try s.rotate(p - 1, q - 1, &aapp, aaqq, cos.aapq, cos.rotok, false, &c.mxsinj);
                                } else {
                                    if (ir1 == 0) c.notrot += 1;
                                    c.pskipped += 1;
                                }
                            } else {
                                if (ir1 == 0) c.notrot += 1;
                                c.pskipped += 1;
                            }
                            if (skipping and c.pskipped > rowskip) {
                                if (ir1 == 0) aapp = -aapp;
                                c.notrot = 0;
                                break;
                            }
                        }
                        sva[p - 1] = aapp;
                    } else {
                        sva[p - 1] = aapp;
                        if (ir1 == 0 and aapp == 0) c.notrot += @min(igl + kbl - 1, n) - p;
                    }
                }
            }
            // the off-diagonal blocks
            igl = (ibr - 1) * kbl + 1;
            for (ibr + 1..nbl + 1) |jbc| {
                const jgl = (jbc - 1) * kbl + 1;
                if (try s.offBlock(&c, skipping, rowskip, blskip, igl, @min(igl + kbl - 1, n), jgl, @min(jgl + kbl - 1, n))) break;
            }
            for (igl..@min(igl + kbl - 1, n) + 1) |p| sva[p - 1] = @abs(sva[p - 1]);
        }
        if (s.sweepDone(c, i, n, &swband, emptsw, set.conv)) return .{ .converged = true, .sweeps = i, .mxaapq = c.mxaapq, .mxsinj = c.mxsinj };
    }
    return .{ .converged = false, .sweeps = nsweep, .mxaapq = c.mxaapq, .mxsinj = c.mxsinj };
}
