//! `xTGSJA`: the generalized SVD of two upper triangular matrices by
//! Jacobi-like rotations, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dtgsja.f`, `ztgsja.f`, `dlapll.f`, `zlapll.f`,
//! OpenBLAS v0.3.34-317; modified BSD), over `lags2`. The reference's
//! 1-based indices are kept. For `ggsvd3` (#999, #1003).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const auxiliary = @import("auxiliary.zig");
const blas_calls = @import("blas_calls.zig");
const bdsqr = @import("bdsqr.zig");
const schur = @import("schur.zig");
const rotations = @import("lags2.zig");
const strided = rstd.math.kernels.blas.strided;

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const SchurVectors = schur.SchurVectors;

/// `dtgsja.f`'s `MAXIT`: the most cycles.
const maxit = 40;

/// What `tgsja` returns: `NoConvergence` for the reference's `INFO = 1`
/// (no convergence in `maxit` cycles; `A`, `B`, `U`, `V`, `Q` as left by
/// the last), a slice too short (`alpha`, `beta` under `n`, `work` under
/// `2n`) or a leading dimension too small; the allocator's and
/// cancellation.
pub const TgsjaError = error{NoConvergence} || interface.ShapeError || ops.Error;

/// `?TGSJA`: for `A` (`m x n`) and `B` (`p x n`) in `ggsvp3`'s form (`A`'s
/// last `l` columns' rows `k..k + l` and `B`'s first `l` rows upper
/// triangular, `A`'s first `k` rows' last `n - k` columns too), rotates
/// `(A, B) := (Uᴴ A Q, Vᴴ B Q)` until `Uᴴ A Q`'s `l x l` block and `B`'s
/// are in the generalized SVD's form, `alpha` and `beta` (`n`) its cosines
/// and sines (`k` ones then `l` pairs, as the reference), the `R` of it in
/// `A` (and `B` when `m < k + l`), its diagonal real. `U` (`m x m`), `V`
/// (`p x p`), `Q` (`n x n`) are taken from the identity or multiplied by
/// the rotations as `jobu`, `jobv`, `jobq` ask. `tola`, `tolb` are the
/// convergence thresholds (`ggsvp3`'s). Returns the cycles taken.
pub fn tgsja(comptime T: type, io: Io, jobu: SchurVectors, jobv: SchurVectors, jobq: SchurVectors, m: usize, p: usize, n: usize, k: usize, l: usize, a: []T, lda: usize, b: []T, ldb: usize, tola: Float(T), tolb: Float(T), alpha: []Float(T), beta: []Float(T), u: []T, ldu: usize, v: []T, ldv: usize, q: []T, ldq: usize, work: []T) TgsjaError!usize {
    comptime ops.requireFloat(T, "tgsja");
    const F = Float(T);
    try util.holds(a.len, m, n, lda);
    try util.holds(b.len, p, n, ldb);
    if (jobu != .none) try util.holds(u.len, m, m, ldu);
    if (jobv != .none) try util.holds(v.len, p, p, ldv);
    if (jobq != .none) try util.holds(q.len, n, n, ldq);
    if (alpha.len < n or beta.len < n or work.len < 2 * n) return error.SliceTooShort;
    if (jobu == .from_identity) identity(T, m, u, ldu);
    if (jobv == .from_identity) identity(T, p, v, ldv);
    if (jobq == .from_identity) identity(T, n, q, ldq);
    const A = Grid(T){ .x = a, .ld = lda };
    const B = Grid(T){ .x = b, .ld = ldb };
    const U = Grid(T){ .x = u, .ld = ldu };
    const V = Grid(T){ .x = v, .ld = ldv };
    const Q = Grid(T){ .x = q, .ld = ldq };
    const re = struct {
        fn f(x: T) F {
            return ops.re(T, x);
        }
    }.f;
    const c0 = n - l;
    var upper = false;
    var kcycle: usize = 1;
    const converged = while (kcycle <= maxit) : (kcycle += 1) {
        upper = !upper;
        for (1..@max(l, 1)) |i| for (i + 1..l + 1) |j| {
            var a1: F = 0;
            var a2 = ops.zero(T);
            var a3: F = 0;
            if (k + i <= m) a1 = re(A.get(k + i, c0 + i));
            if (k + j <= m) a3 = re(A.get(k + j, c0 + j));
            const b1 = re(B.get(i, c0 + i));
            const b3 = re(B.get(j, c0 + j));
            var b2: T = undefined;
            if (upper) {
                if (k + i <= m) a2 = A.get(k + i, c0 + j);
                b2 = B.get(i, c0 + j);
            } else {
                if (k + j <= m) a2 = A.get(k + j, c0 + i);
                b2 = B.get(j, c0 + i);
            }
            const r = if (comptime isComplex(T)) rotations.lags2Complex(T, upper, a1, a2, a3, b1, b2, b3) else rotations.lags2(T, upper, a1, a2, a3, b1, b2, b3);
            // `ZROT` takes the rows' sines conjugated
            const snu_row = ops.conj(T, r.snu);
            const snv_row = ops.conj(T, r.snv);
            if (k + j <= m) try rot(io, T, l, A.at(k + j, c0 + 1), lda, A.at(k + i, c0 + 1), lda, r.csu, snu_row);
            try rot(io, T, l, B.at(j, c0 + 1), ldb, B.at(i, c0 + 1), ldb, r.csv, snv_row);
            try rot(io, T, @min(k + l, m), A.at(1, c0 + j), 1, A.at(1, c0 + i), 1, r.csq, r.snq);
            try rot(io, T, l, B.at(1, c0 + j), 1, B.at(1, c0 + i), 1, r.csq, r.snq);
            if (upper) {
                if (k + i <= m) A.set(k + i, c0 + j, ops.zero(T));
                B.set(i, c0 + j, ops.zero(T));
            } else {
                if (k + j <= m) A.set(k + j, c0 + i, ops.zero(T));
                B.set(j, c0 + i, ops.zero(T));
            }
            if (comptime isComplex(T)) {
                // the diagonal made real again
                if (k + i <= m) A.set(k + i, c0 + i, ops.scalar(T, re(A.get(k + i, c0 + i))));
                if (k + j <= m) A.set(k + j, c0 + j, ops.scalar(T, re(A.get(k + j, c0 + j))));
                B.set(i, c0 + i, ops.scalar(T, re(B.get(i, c0 + i))));
                B.set(j, c0 + j, ops.scalar(T, re(B.get(j, c0 + j))));
            }
            if (jobu != .none and k + j <= m) try rot(io, T, m, U.at(1, k + j), 1, U.at(1, k + i), 1, r.csu, r.snu);
            if (jobv != .none) try rot(io, T, p, V.at(1, j), 1, V.at(1, i), 1, r.csv, r.snv);
            if (jobq != .none) try rot(io, T, n, Q.at(1, c0 + j), 1, Q.at(1, c0 + i), 1, r.csq, r.snq);
        };
        if (!upper) {
            // the rows' pairs' smallest singular values
            var err: F = 0;
            for (1..@min(l, m -| k) + 1) |i| {
                const len = l - i + 1;
                const x = work[0..len];
                const y = work[n..][0..len];
                for (0..len) |c| {
                    x[c] = A.get(k + i, c0 + i + c);
                    y[c] = B.get(i, c0 + i + c);
                }
                err = @max(err, try lapll(io, T, x, y));
            }
            if (@abs(err) <= @min(tola, tolb)) break true;
        }
    } else false;
    if (!converged) return error.NoConvergence;
    const hugenum = std.math.floatMax(F);
    for (0..k) |i| {
        alpha[i] = 1;
        beta[i] = 0;
    }
    for (1..@min(l, m -| k) + 1) |i| {
        const len = l - i + 1;
        const a1 = re(A.get(k + i, c0 + i));
        const b1 = re(B.get(i, c0 + i));
        const gamma = b1 / a1;
        if (gamma <= hugenum and gamma >= -hugenum) {
            if (gamma < 0) {
                try blas_calls.scal(io, T, len, -1, B.at(i, c0 + i), ldb);
                if (jobv != .none) try blas_calls.scal(io, T, p, -1, V.at(1, i), 1);
            }
            const g = auxiliary.lartg(F, @abs(gamma), 1);
            beta[k + i - 1] = g.c;
            alpha[k + i - 1] = g.s;
            if (alpha[k + i - 1] >= beta[k + i - 1]) {
                try blas_calls.scal(io, T, len, 1 / alpha[k + i - 1], A.at(k + i, c0 + i), lda);
            } else {
                try blas_calls.scal(io, T, len, 1 / beta[k + i - 1], B.at(i, c0 + i), ldb);
                for (0..len) |c| A.set(k + i, c0 + i + c, B.get(i, c0 + i + c));
            }
        } else {
            alpha[k + i - 1] = 0;
            beta[k + i - 1] = 1;
            for (0..len) |c| A.set(k + i, c0 + i + c, B.get(i, c0 + i + c));
        }
    }
    for (@min(m, k + l) + 1..k + l + 1) |i| {
        alpha[i - 1] = 0;
        beta[i - 1] = 1;
    }
    for (@min(k + l, n) + 1..n + 1) |i| {
        alpha[i - 1] = 0;
        beta[i - 1] = 0;
    }
    return kcycle;
}

/// `DROT`, or for complex `ZROT` (`x := c x + s y`, `y := c y - conj(s) x`).
fn rot(io: Io, comptime T: type, n: usize, x: [*]T, incx: usize, y: [*]T, incy: usize, c: Float(T), s: T) ops.Error!void {
    if (comptime isComplex(T)) return blas_calls.zrot(T, n, x, incx, y, incy, c, s);
    return blas_calls.rot(io, T, n, x, incx, y, incy, c, s);
}

fn identity(comptime T: type, n: usize, x: []T, ld: usize) void {
    for (0..n) |j| for (0..n) |i| {
        x[i + j * ld] = ops.scalar(T, if (i == j) 1 else 0);
    };
}

/// A column-major matrix with the reference's 1-based `(i, j)`.
fn Grid(comptime T: type) type {
    return struct {
        x: []T,
        ld: usize,

        fn get(g: @This(), i: usize, j: usize) T {
            return g.x[(i - 1) + (j - 1) * g.ld];
        }

        fn set(g: @This(), i: usize, j: usize, val: T) void {
            g.x[(i - 1) + (j - 1) * g.ld] = val;
        }

        fn at(g: @This(), i: usize, j: usize) [*]T {
            return g.x[(i - 1) + (j - 1) * g.ld ..].ptr;
        }
    };
}

/// `xLAPLL`: the smaller singular value of the `len x 2` `[x y]` (both
/// overwritten), by a Householder reflection then `las2` (complex: on the
/// moduli).
fn lapll(io: Io, comptime T: type, x: []T, y: []T) ops.Error!Float(T) {
    const len = x.len;
    if (len <= 1) return 0;
    var x0 = x[0];
    const tau = try auxiliary.larfg(io, T, &x0, strided.Strided(T).of(x[1..]));
    const a11 = x0;
    x[0] = ops.one(T);
    const d = try blas_calls.dot(io, T, true, len, x.ptr, 1, y.ptr, 1);
    const c = ops.neg(T, ops.mul(T, ops.conj(T, tau), d));
    try blas_calls.axpy(io, T, len, c, x.ptr, 1, y.ptr, 1);
    var y1 = y[1];
    _ = try auxiliary.larfg(io, T, &y1, strided.Strided(T).of(y[2..]));
    return bdsqr.las2(Float(T), ops.abs(T, a11), ops.abs(T, y[0]), ops.abs(T, y1)).ssmin;
}
