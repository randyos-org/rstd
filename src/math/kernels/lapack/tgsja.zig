//! `xTGSJA` for real pencils: the generalized SVD of two upper triangular
//! matrices by Jacobi-like rotations, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dtgsja.f`, `dlapll.f`, OpenBLAS v0.3.34-317;
//! modified BSD), over `lags2`. The reference's 1-based indices are kept.
//! For `ggsvd3` (#999).

const std = @import("std");
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const auxiliary = @import("auxiliary.zig");
const blas_calls = @import("blas_calls.zig");
const bdsqr = @import("bdsqr.zig");
const schur = @import("schur.zig");
const rotations = @import("lags2.zig");
const strided = @import("../blas/strided.zig");

const Io = std.Io;
const SchurVectors = schur.SchurVectors;
const lags2 = rotations.lags2;

/// `dtgsja.f`'s `MAXIT`: the most cycles.
const maxit = 40;

/// What `tgsja` returns: `NoConvergence` for the reference's `INFO = 1`
/// (no convergence in `maxit` cycles; `A`, `B`, `U`, `V`, `Q` as left by
/// the last), a slice too short (`alpha`, `beta` under `n`, `work` under
/// `2n`) or a leading dimension too small; the allocator's and
/// cancellation.
pub const TgsjaError = error{NoConvergence} || interface.ShapeError || ops.Error;

/// `DTGSJA`: for `A` (`m x n`) and `B` (`p x n`) in `ggsvp3`'s form (`A`'s
/// last `l` columns' rows `k..k + l` and `B`'s first `l` rows upper
/// triangular, `A`'s first `k` rows' last `n - k` columns too), rotates
/// `(A, B) := (Uᵀ A Q, Vᵀ B Q)` until `Uᵀ A Q`'s `l x l` block and `B`'s
/// are in the generalized SVD's form, `alpha` and `beta` (`n`) its cosines
/// and sines (`k` ones then `l` pairs, as the reference), the `R` of it in
/// `A` (and `B` when `m < k + l`). `U` (`m x m`), `V` (`p x p`), `Q` (`n x
/// n`) are taken from the identity or multiplied by the rotations as
/// `jobu`, `jobv`, `jobq` ask. `tola`, `tolb` are the convergence
/// thresholds (`ggsvp3`'s). Returns the cycles taken.
pub fn tgsja(comptime F: type, io: Io, jobu: SchurVectors, jobv: SchurVectors, jobq: SchurVectors, m: usize, p: usize, n: usize, k: usize, l: usize, a: []F, lda: usize, b: []F, ldb: usize, tola: F, tolb: F, alpha: []F, beta: []F, u: []F, ldu: usize, v: []F, ldv: usize, q: []F, ldq: usize, work: []F) TgsjaError!usize {
    comptime ops.requireReal(F, "tgsja");
    try util.holds(a.len, m, n, lda);
    try util.holds(b.len, p, n, ldb);
    if (jobu != .none) try util.holds(u.len, m, m, ldu);
    if (jobv != .none) try util.holds(v.len, p, p, ldv);
    if (jobq != .none) try util.holds(q.len, n, n, ldq);
    if (alpha.len < n or beta.len < n or work.len < 2 * n) return error.SliceTooShort;
    if (jobu == .from_identity) identity(F, m, u, ldu);
    if (jobv == .from_identity) identity(F, p, v, ldv);
    if (jobq == .from_identity) identity(F, n, q, ldq);
    const A = Grid(F){ .x = a, .ld = lda };
    const B = Grid(F){ .x = b, .ld = ldb };
    const U = Grid(F){ .x = u, .ld = ldu };
    const V = Grid(F){ .x = v, .ld = ldv };
    const Q = Grid(F){ .x = q, .ld = ldq };
    const c0 = n - l;
    var upper = false;
    var kcycle: usize = 1;
    const converged = while (kcycle <= maxit) : (kcycle += 1) {
        upper = !upper;
        for (1..@max(l, 1)) |i| for (i + 1..l + 1) |j| {
            var a1: F = 0;
            var a2: F = 0;
            var a3: F = 0;
            if (k + i <= m) a1 = A.get(k + i, c0 + i);
            if (k + j <= m) a3 = A.get(k + j, c0 + j);
            const b1 = B.get(i, c0 + i);
            const b3 = B.get(j, c0 + j);
            var b2: F = undefined;
            if (upper) {
                if (k + i <= m) a2 = A.get(k + i, c0 + j);
                b2 = B.get(i, c0 + j);
            } else {
                if (k + j <= m) a2 = A.get(k + j, c0 + i);
                b2 = B.get(j, c0 + i);
            }
            const r = lags2(F, upper, a1, a2, a3, b1, b2, b3);
            if (k + j <= m) try blas_calls.rot(io, F, l, A.at(k + j, c0 + 1), lda, A.at(k + i, c0 + 1), lda, r.csu, r.snu);
            try blas_calls.rot(io, F, l, B.at(j, c0 + 1), ldb, B.at(i, c0 + 1), ldb, r.csv, r.snv);
            try blas_calls.rot(io, F, @min(k + l, m), A.at(1, c0 + j), 1, A.at(1, c0 + i), 1, r.csq, r.snq);
            try blas_calls.rot(io, F, l, B.at(1, c0 + j), 1, B.at(1, c0 + i), 1, r.csq, r.snq);
            if (upper) {
                if (k + i <= m) A.set(k + i, c0 + j, 0);
                B.set(i, c0 + j, 0);
            } else {
                if (k + j <= m) A.set(k + j, c0 + i, 0);
                B.set(j, c0 + i, 0);
            }
            if (jobu != .none and k + j <= m) try blas_calls.rot(io, F, m, U.at(1, k + j), 1, U.at(1, k + i), 1, r.csu, r.snu);
            if (jobv != .none) try blas_calls.rot(io, F, p, V.at(1, j), 1, V.at(1, i), 1, r.csv, r.snv);
            if (jobq != .none) try blas_calls.rot(io, F, n, Q.at(1, c0 + j), 1, Q.at(1, c0 + i), 1, r.csq, r.snq);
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
                err = @max(err, try lapll(io, F, x, y));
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
        const a1 = A.get(k + i, c0 + i);
        const b1 = B.get(i, c0 + i);
        const gamma = b1 / a1;
        if (gamma <= hugenum and gamma >= -hugenum) {
            if (gamma < 0) {
                try blas_calls.scal(io, F, len, -1, B.at(i, c0 + i), ldb);
                if (jobv != .none) try blas_calls.scal(io, F, p, -1, V.at(1, i), 1);
            }
            const g = auxiliary.lartg(F, @abs(gamma), 1);
            beta[k + i - 1] = g.c;
            alpha[k + i - 1] = g.s;
            if (alpha[k + i - 1] >= beta[k + i - 1]) {
                try blas_calls.scal(io, F, len, 1 / alpha[k + i - 1], A.at(k + i, c0 + i), lda);
            } else {
                try blas_calls.scal(io, F, len, 1 / beta[k + i - 1], B.at(i, c0 + i), ldb);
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

fn identity(comptime F: type, n: usize, x: []F, ld: usize) void {
    for (0..n) |j| for (0..n) |i| {
        x[i + j * ld] = if (i == j) 1 else 0;
    };
}

/// A column-major matrix with the reference's 1-based `(i, j)`.
fn Grid(comptime F: type) type {
    return struct {
        x: []F,
        ld: usize,

        fn get(g: @This(), i: usize, j: usize) F {
            return g.x[(i - 1) + (j - 1) * g.ld];
        }

        fn set(g: @This(), i: usize, j: usize, val: F) void {
            g.x[(i - 1) + (j - 1) * g.ld] = val;
        }

        fn at(g: @This(), i: usize, j: usize) [*]F {
            return g.x[(i - 1) + (j - 1) * g.ld ..].ptr;
        }
    };
}

/// `DLAPLL`: the smaller singular value of the `len x 2` `[x y]` (both
/// overwritten), by a Householder reflection then `las2`.
fn lapll(io: Io, comptime F: type, x: []F, y: []F) ops.Error!F {
    const len = x.len;
    if (len <= 1) return 0;
    var x0 = x[0];
    const tau = try auxiliary.larfg(io, F, &x0, strided.Strided(F).of(x[1..]));
    const a11 = x0;
    x[0] = 1;
    const c = -tau * (try blas_calls.dot(io, F, false, len, x.ptr, 1, y.ptr, 1));
    try blas_calls.axpy(io, F, len, c, x.ptr, 1, y.ptr, 1);
    var y1 = y[1];
    _ = try auxiliary.larfg(io, F, &y1, strided.Strided(F).of(y[2..]));
    return bdsqr.las2(F, a11, y[0], y1).ssmin;
}
