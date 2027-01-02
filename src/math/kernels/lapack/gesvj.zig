//! `xGESVJ`: the one-sided Jacobi SVD, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dgesvj.f`, OpenBLAS v0.3.34-794-gdbf2c24c9; modified
//! BSD), over `gsvj0`, `gsvj1` and `jacobi_pair.zig` (#1025); complex as
//! `zgesvj.f` (#1028).
//! Indices are 0-based; the loops keep the reference's 1-based ones.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const blas = @import("blas_calls.zig");
const norm = @import("norm.zig");
const auxiliary = @import("auxiliary.zig");
const strided = rstd.math.kernels.blas.strided;
const jacobi = @import("jacobi_pair.zig");
const sweeps0 = @import("gsvj0.zig");
const sweeps1 = @import("gsvj1.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
pub const RotationJob = sweeps0.RotationJob;
const column = jacobi.column;

/// `NSWEEP`: the most sweeps.
const nsweep = 30;
/// `SWBAND`: the sweeps that may skip rows and blocks, as `dgesvj.f` sets it.
const swband0 = 3;
/// `KBL`'s bound and `ROWSKIP`'s.
const kbl_max = sweeps0.kbl_max;

/// `JOBA`: `A` upper triangular, lower triangular, or general.
pub const MatrixShape = enum { upper, lower, general };

/// `JOBU`: no `U` (`'N'`); `U` into `A` (`'U'`); `U` into `A` with the
/// convergence tolerance `ctol eps` given, `ctol > 1` (`'C'`).
pub fn LeftJob(comptime F: type) type {
    return union(enum) { none, compute, compute_tol: F };
}

/// What `gesvj` reports (`dgesvj.f`'s `WORK(1)` to `WORK(6)` and `INFO`):
/// the singular values are `scale * sva`; `rank` of them are nonzero, `safe`
/// of them above underflow (`scale * sva > safmin`); `sweeps` run, the
/// last one's largest cosine `mxaapq` and sine `mxsinj`; `converged` false
/// is the reference's `INFO = NSWEEP - 1`.
pub fn Jacobi(comptime F: type) type {
    return struct { scale: F, rank: usize, safe: usize, sweeps: usize, mxaapq: F, mxsinj: F, converged: bool };
}

/// What `gesvj` returns: `TooManyColumns` for `n > m`; `ToleranceTooSmall`
/// for `ctol <= 1`; `TooManyRows` where `m eps >= 1`; `ColumnOverflow` for a
/// column norm past overflow (`INFO = -6`); a slice too short (`sva` under
/// `n`, `A`, `V`) or a leading dimension too small; the allocator's and
/// cancellation.
pub const GesvjError = error{ TooManyColumns, ToleranceTooSmall, TooManyRows, ColumnOverflow } || interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `DGESVJ` (`dgesvj.f`): the SVD `A = U Σ Vᵀ` of the `m x n` (`n <= m`)
/// `A` by one-sided Jacobi (Drmač and Veselić), `A`'s `shape` known: `sva`
/// returns `Σ / scale`, with `jobu` `A` returns `U`'s `n` columns, and with
/// `jobv` `V` (`n x n`, `.compute`) or `V`'s `mv` rows times it (`.apply`).
/// Upper and lower triangular `A` past 64 columns first take `gsvj0` and
/// `gsvj1` on their blocks, as the reference.
pub fn gesvj(allocator: Allocator, io: Io, comptime T: type, shape: MatrixShape, jobu: LeftJob(Float(T)), jobv: RotationJob, m: usize, n: usize, a: []T, lda: usize, sva: []Float(T), mv: usize, v: []T, ldv: usize) GesvjError!Jacobi(Float(T)) {
    comptime ops.requireFloat(T, "gesvj");
    const F = Float(T);
    const complex = comptime isComplex(T);
    const lsvec = jobu == .compute;
    const uctol = jobu == .compute_tol;
    const rsvec = jobv == .compute;
    const applv = jobv == .apply;
    if (n > m) return error.TooManyColumns;
    try util.holds(a.len, m, n, lda);
    if (sva.len < n) return error.SliceTooShort;
    if (rsvec) try util.holds(v.len, n, n, ldv);
    if (applv) try util.holds(v.len, mv, n, ldv);
    const none: Jacobi(F) = .{ .scale = 1, .rank = 0, .safe = 0, .sweeps = 0, .mxaapq = 0, .mxsinj = 0, .converged = true };
    if (@min(m, n) == 0) return none;
    const mf: F = @floatFromInt(m);
    const nf: F = @floatFromInt(n);
    const ctol: F = switch (jobu) {
        .compute_tol => |t| if (t <= 1) return error.ToleranceTooSmall else t,
        else => if (lsvec or rsvec or applv) @sqrt(mf) else mf,
    };
    // `DLAMCH('Epsilon')`, half `floatEps`
    const epsln = std.math.floatEps(F) / 2;
    const sfmin = std.math.floatMin(F);
    const big = std.math.floatMax(F);
    const tol = ctol * epsln;
    if (mf * epsln >= 1) return error.TooManyRows;
    const mvl: usize = switch (jobv) {
        .none => 0,
        .compute => n,
        .apply => mv,
    };
    if (rsvec) auxiliary.laset(T, null, n, n, ops.zero(T), ops.one(T), v, ldv) catch unreachable;

    // the column norms, scaled by `skl` where they would overflow
    var skl = 1 / @sqrt(mf * nf);
    var noscale = true;
    var goscale = true;
    for (1..n + 1) |p| {
        const col = a[(p - 1) * lda ..];
        const seg = switch (shape) {
            .lower => col[p - 1 .. m],
            .upper => col[0..p],
            .general => col[0..m],
        };
        var aapp: F = 0;
        var aaqq: F = 1;
        norm.lassq(T, strided.ConstStrided(T).of(seg), &aapp, &aaqq);
        if (aapp > big) return error.ColumnOverflow;
        aaqq = @sqrt(aaqq);
        const tbig = if (aaqq > 1) big / aaqq else big;
        if (aapp < tbig and noscale) {
            sva[p - 1] = aapp * aaqq;
        } else {
            noscale = false;
            sva[p - 1] = aapp * (aaqq * skl);
            if (goscale) {
                goscale = false;
                for (sva[0 .. p - 1]) |*x| x.* *= skl;
            }
        }
    }
    if (noscale) skl = 1;
    var aapp: F = 0;
    var aaqq = big;
    for (sva[0..n]) |x| {
        if (x != 0) aaqq = @min(aaqq, x);
        aapp = @max(aapp, x);
    }
    if (aapp == 0) {
        if (lsvec) auxiliary.laset(T, null, m, n, ops.zero(T), ops.one(T), a, lda) catch unreachable;
        return none;
    }
    if (n == 1) {
        if (lsvec) auxiliary.lascl(T, false, sva[0], skl, column(T, a[0..m]));
        return .{ .scale = 1 / skl, .rank = @intFromBool(sva[0] >= sfmin), .safe = 0, .sweeps = 0, .mxaapq = 0, .mxsinj = 0, .converged = true };
    }

    // `A` and `sva` scaled so the sweeps neither overflow nor underflow
    const sn = @sqrt(sfmin / epsln);
    var temp1 = @sqrt(big / nf);
    if (aapp <= sn or aaqq >= temp1 or (sn <= aaqq and aapp <= temp1)) {
        temp1 = @min(big, temp1 / aapp);
    } else if (aaqq <= sn and aapp <= temp1) {
        temp1 = @min(sn / aaqq, big / (aapp * @sqrt(nf)));
    } else if (aaqq >= sn and aapp >= temp1) {
        temp1 = @max(sn / aaqq, temp1 / aapp);
    } else if (aaqq <= sn and aapp >= temp1) {
        temp1 = @min(sn / aaqq, big / (@sqrt(nf) * aapp));
    } else temp1 = 1;
    if (temp1 != 1) auxiliary.lascl(F, false, 1, temp1, column(F, sva[0..n]));
    skl *= temp1;
    if (skl != 1) {
        scaleShape(T, shape, m, n, a, lda, skl);
        skl = 1 / skl;
    }

    // `WORK`: the columns' scales `d` (complex: `CWORK`'s phases), then `gsvj0`'s `m`
    const work = try allocator.alloc(T, n + m);
    defer allocator.free(work);
    const d = work[0..n];
    @memset(d, ops.one(T));
    const wk = work[n..];
    const kbl: usize = @min(kbl_max, n);

    // triangular `A`: its blocks first
    if ((shape == .lower or shape == .upper) and n > @max(64, 4 * kbl)) {
        const n4 = n / 4;
        const n2 = n / 2;
        const n34 = 3 * n4;
        const q: usize = if (applv) 0 else 1;
        const Sub = struct {
            a: []T,
            lda: usize,
            v: []T,
            ldv: usize,
            q: usize,
            fn at(s: @This(), i: usize, j: usize) []T {
                return s.a[i + j * s.lda ..];
            }
            fn vat(s: @This(), j: usize) []T {
                return if (s.v.len == 0) s.v else s.v[j * s.q + j * s.ldv ..];
            }
        };
        const sub: Sub = .{ .a = a, .lda = lda, .v = v, .ldv = ldv, .q = q };
        const g0 = sweeps0.gsvj0;
        const g1 = sweeps1.gsvj1;
        if (shape == .lower) {
            _ = try g0(T, io, jobv, m - n34, n - n34, sub.at(n34, n34), lda, d[n34..], sva[n34..], mvl, sub.vat(n34), ldv, epsln, sfmin, tol, 2, wk);
            _ = try g0(T, io, jobv, m - n2, n34 - n2, sub.at(n2, n2), lda, d[n2..], sva[n2..], mvl, sub.vat(n2), ldv, epsln, sfmin, tol, 2, wk);
            _ = try g1(T, io, jobv, m - n2, n - n2, n4, sub.at(n2, n2), lda, d[n2..], sva[n2..], mvl, sub.vat(n2), ldv, epsln, sfmin, tol, 1, wk);
            _ = try g0(T, io, jobv, m - n4, n2 - n4, sub.at(n4, n4), lda, d[n4..], sva[n4..], mvl, sub.vat(n4), ldv, epsln, sfmin, tol, 1, wk);
            _ = try g0(T, io, jobv, m, n4, a, lda, d, sva, mvl, v, ldv, epsln, sfmin, tol, 1, wk);
            _ = try g1(T, io, jobv, m, n2, n4, a, lda, d, sva, mvl, v, ldv, epsln, sfmin, tol, 1, wk);
        } else {
            _ = try g0(T, io, jobv, n4, n4, a, lda, d, sva, mvl, v, ldv, epsln, sfmin, tol, 2, wk);
            _ = try g0(T, io, jobv, n2, n4, sub.at(0, n4), lda, d[n4..], sva[n4..], mvl, sub.vat(n4), ldv, epsln, sfmin, tol, 1, wk);
            _ = try g1(T, io, jobv, n2, n2, n4, a, lda, d, sva, mvl, v, ldv, epsln, sfmin, tol, 1, wk);
            _ = try g0(T, io, jobv, n2 + n4, n4, sub.at(0, n2), lda, d[n2..], sva[n2..], mvl, sub.vat(n2), ldv, epsln, sfmin, tol, 1, wk);
        }
    }

    // the sweeps, then the columns sorted by `sva`
    var s = jacobi.Pair(T).init(io, m, a, lda, d, sva, if (jobv == .none) null else v, ldv, mvl, wk, epsln, sfmin, tol);
    // `zgesvj.f`'s sweeps leave `CWORK` as `zgsvj0` left it
    s.phases = !complex;
    const out = try sweeps0.sweepAll(T, s, n, nsweep, .{ .swband = swband0, .blskip = kbl * kbl, .conv = @sqrt(nf) });
    try s.sortColumns(n);
    var n4: usize = 0;
    var n2: usize = 0;
    for (sva[0..n]) |x| if (x != 0) {
        n4 += 1;
        if (x * skl > sfmin) n2 += 1;
    };

    // `U`'s columns normalized, `V`'s scaled back
    if (complex) {
        // `zgesvj.f`: `U`'s first `n4` columns by `ZLASCL`, every `V` column normalized
        if (lsvec or uctol) for (0..n4) |p| {
            auxiliary.lascl(T, false, if (sva[p] > 0) sva[p] else 1, 1, column(T, a[p * lda ..][0..m]));
        };
        if (rsvec or applv) for (0..n) |p| {
            const col = v[p * ldv ..].ptr;
            try blas.scal(io, T, mvl, 1 / blas.nrm2(io, T, mvl, col, 1), col, 1);
        };
    } else {
        if (lsvec or uctol) for (0..n2) |p| {
            const t: F = if (sva[p] > 0) 1 / sva[p] else 1;
            try blas.scal(io, T, m, d[p] * t, a[p * lda ..].ptr, 1);
        };
        if (rsvec or applv) for (0..n) |p| {
            const col = v[p * ldv ..].ptr;
            const t = if (applv) d[p] else 1 / blas.nrm2(io, T, mvl, col, 1);
            try blas.scal(io, T, mvl, t, col, 1);
        };
    }
    // `scale` folded into `sva` where that is safe
    const fold = if (skl > 1) sva[0] < big / skl else if (skl < 1) sva[@max(n2, 1) - 1] > sfmin / skl else false;
    if (fold) {
        for (sva[0..n]) |*x| x.* *= skl;
        skl = 1;
    }
    return .{ .scale = skl, .rank = n4, .safe = n2, .sweeps = out.sweeps, .mxaapq = out.mxaapq, .mxsinj = out.mxsinj, .converged = out.converged };
}

/// `gesvj`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn gesvjWith(cache: *ScratchCache, io: Io, comptime T: type, shape: MatrixShape, jobu: LeftJob(Float(T)), jobv: RotationJob, m: usize, n: usize, a: []T, lda: usize, sva: []Float(T), mv: usize, v: []T, ldv: usize) GesvjError!Jacobi(Float(T)) {
    return gesvj(cache.allocator(), io, T, shape, jobu, jobv, m, n, a, lda, sva, mv, v, ldv);
}

/// `DLASCL(JOBA, ...)` by `to`: the shape's part of `A` times `to`, in
/// `lascl`'s safe steps.
fn scaleShape(comptime T: type, shape: MatrixShape, m: usize, n: usize, a: []T, lda: usize, to: Float(T)) void {
    switch (shape) {
        .general => auxiliary.lascl(T, false, 1, to, .{ .ptr = a.ptr, .rows = m, .cols = n, .ld = lda }),
        .upper => auxiliary.lascl(T, true, 1, to, .{ .ptr = a.ptr, .rows = m, .cols = n, .ld = lda }),
        .lower => for (0..n) |j| auxiliary.lascl(T, false, 1, to, column(T, a[j + j * lda .. m + j * lda])),
    }
}
