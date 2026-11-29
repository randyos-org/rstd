//! `xGGSVD3` for real pencils: the generalized SVD of `(A, B)`,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dggsvd3.f`, OpenBLAS
//! v0.3.34-317; modified BSD), over `ggsvp3` and `tgsja`. The complex form
//! is #1005 (#1001).

const std = @import("std");
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const preprocess = @import("ggsvp3.zig");
const jacobi = @import("tgsja.zig");
const schur = @import("schur.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const VectorJob = interface.VectorJob;

pub const Ranks = preprocess.Ranks;

/// What `ggsvd3` returns: `NoConvergence` for the reference's `INFO = 1`
/// (`tgsja`'s cycles did not converge), a slice too short (`alpha`, `beta`,
/// `order` under `n`; `u`, `v`, `q` where asked) or a leading dimension too
/// small; the allocator's and cancellation.
pub const Ggsvd3Error = error{NoConvergence} || interface.ShapeError || ops.Error;

/// `?GGSVD3` (`dggsvd3.f`): the generalized SVD `Uᵀ A Q = D1 [0 R]`, `Vᵀ B
/// Q = D2 [0 R]` of the `m x n` `A` and `p x n` `B` (both overwritten, `R`
/// left in `A`, and in `B` where `m < k + l`, as the reference), `k + l` the
/// rank of `[A; B]`: `alpha` and `beta` (`n`) the cosines and sines of
/// `D1`, `D2` (`k` ones then `l` pairs, as `tgsja`), the generalized
/// singular values `alpha / beta`. `order` (`n`) gets the reference's
/// `IWORK`: for `i` in `k..k + min(l, m - k)`, `order[i]` is the row
/// swapped with `i` to sort `alpha` there descending (0-based). `U` (`m x
/// m`), `V` (`p x p`), `Q` (`n x n`) as `jobu`, `jobv`, `jobq` ask.
pub fn ggsvd3(allocator: Allocator, io: Io, comptime F: type, jobu: VectorJob, jobv: VectorJob, jobq: VectorJob, m: usize, n: usize, p: usize, a: []F, lda: usize, b: []F, ldb: usize, alpha: []F, beta: []F, u: []F, ldu: usize, v: []F, ldv: usize, q: []F, ldq: usize, order: []usize) Ggsvd3Error!Ranks {
    comptime ops.requireReal(F, "ggsvd3");
    try util.holds(a.len, m, n, lda);
    try util.holds(b.len, p, n, ldb);
    if (alpha.len < n or beta.len < n or order.len < n) return error.SliceTooShort;
    const wantu = jobu == .compute;
    const wantv = jobv == .compute;
    const wantq = jobq == .compute;
    if (wantu) try util.holds(u.len, m, m, ldu);
    if (wantv) try util.holds(v.len, p, p, ldv);
    if (wantq) try util.holds(q.len, n, n, ldq);
    // `DLANGE('1')` of each, then the reference's tolerances
    const anorm = oneNorm(F, m, n, a, lda);
    const bnorm = oneNorm(F, p, n, b, ldb);
    const ulp = std.math.floatEps(F);
    const unfl = std.math.floatMin(F);
    const tola = @as(F, @floatFromInt(@max(m, n))) * @max(anorm, unfl) * ulp;
    const tolb = @as(F, @floatFromInt(@max(p, n))) * @max(bnorm, unfl) * ulp;
    const r = try preprocess.ggsvp3(allocator, io, F, wantu, wantv, wantq, m, p, n, a, lda, b, ldb, tola, tolb, u, ldu, v, ldv, q, ldq);
    const work = try allocator.alloc(F, @max(2 * n, 1));
    defer allocator.free(work);
    const acc = struct {
        fn f(want: bool) schur.SchurVectors {
            return if (want) .accumulate else .none;
        }
    }.f;
    _ = jacobi.tgsja(F, io, acc(wantu), acc(wantv), acc(wantq), m, p, n, r.k, r.l, a, lda, b, ldb, tola, tolb, alpha, beta, u, ldu, v, ldv, q, ldq, work) catch |e| switch (e) {
        error.NoConvergence, error.OutOfMemory, error.Canceled => |x| return x,
        // checked above
        error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
    };
    // the sort's pivots, `alpha` itself left in place, as the reference
    @memcpy(work[0..n], alpha[0..n]);
    const k = r.k;
    const ibnd = @min(r.l, m -| k);
    for (0..ibnd) |i| {
        var isub = i;
        var smax = work[k + i];
        for (i + 1..ibnd) |j| if (work[k + j] > smax) {
            isub = j;
            smax = work[k + j];
        };
        if (isub != i) {
            work[k + isub] = work[k + i];
            work[k + i] = smax;
        }
        order[k + i] = k + isub;
    }
    return r;
}

fn oneNorm(comptime F: type, m: usize, n: usize, x: []const F, ld: usize) F {
    var worst: F = 0;
    for (0..n) |j| {
        var s: F = 0;
        for (x[j * ld ..][0..m]) |e| s += @abs(e);
        worst = @max(worst, s);
    }
    return worst;
}
