//! `xGGSVP3` for real pencils: orthogonal preprocessing of `(A, B)` for the
//! generalized SVD, Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/
//! dggsvp3.f`, `dlapmt.f`, OpenBLAS v0.3.34-317; modified BSD), over
//! `geqp3` and the unblocked QR and RQ steps of `qr_small.zig`. The
//! reference's 1-based indices are kept. For `ggsvd3` (#1000, #1001).

const std = @import("std");
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const qr_pivot = @import("qr_pivot.zig");
const qr_small = @import("qr_small.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

/// `ggsvp3`'s `K` and `L`: the effective ranks it found.
pub const Ranks = struct { k: usize, l: usize };

/// What `ggsvp3` returns: a slice too short or a leading dimension too
/// small; the allocator's and cancellation.
pub const Ggsvp3Error = interface.ShapeError || ops.Error;

/// `DGGSVP3`: `Uᵀ A Q` and `Vᵀ B Q` (`A` `m x n`, `B` `p x n`, both
/// overwritten) into the form `tgsja` takes: `B`'s first `l` rows' last `l`
/// columns upper triangular and the rest zero, `A`'s first `k` rows' last
/// `n - l` columns `[0 R11]` with `R11` upper triangular and its next rows'
/// last `l` columns upper triangular, `k + l` the numerical rank of `[A;
/// B]` by `tola` and `tolb`. `U` (`m x m`), `V` (`p x p`), `Q` (`n x n`)
/// are formed as `wantu`, `wantv`, `wantq` ask.
pub fn ggsvp3(allocator: Allocator, io: Io, comptime F: type, wantu: bool, wantv: bool, wantq: bool, m: usize, p: usize, n: usize, a: []F, lda: usize, b: []F, ldb: usize, tola: F, tolb: F, u: []F, ldu: usize, v: []F, ldv: usize, q: []F, ldq: usize) Ggsvp3Error!Ranks {
    comptime ops.requireReal(F, "ggsvp3");
    try util.holds(a.len, m, n, lda);
    try util.holds(b.len, p, n, ldb);
    if (wantu) try util.holds(u.len, m, m, ldu);
    if (wantv) try util.holds(v.len, p, p, ldv);
    if (wantq) try util.holds(q.len, n, n, ldq);
    const A = Grid(F){ .x = a, .ld = lda };
    const B = Grid(F){ .x = b, .ld = ldb };
    const U = Grid(F){ .x = u, .ld = ldu };
    const V = Grid(F){ .x = v, .ld = ldv };
    const Q = Grid(F){ .x = q, .ld = ldq };
    const most = @max(m, n, p, 1);
    const tau = try allocator.alloc(F, most);
    defer allocator.free(tau);
    const jpvt = try allocator.alloc(usize, @max(n, 1));
    defer allocator.free(jpvt);
    const tmp = try allocator.alloc(F, @max(m, n, 1) * @max(n, 1));
    defer allocator.free(tmp);
    // `B P = V [S11; 0]`, `A := A P`
    @memset(jpvt, 0);
    try pivoted(allocator, io, F, p, n, b, ldb, jpvt, tau);
    lapmt(F, m, n, a, lda, jpvt, tmp);
    var l: usize = 0;
    for (1..@min(p, n) + 1) |i| {
        if (@abs(B.get(i, i)) > tolb) l += 1;
    }
    if (wantv) {
        V.zero(1, p, 1, p);
        if (p > 1) for (1..@min(n, p - 1) + 1) |j| for (j + 1..p + 1) |i| {
            V.set(i, j, B.get(i, j));
        };
        qr_small.org2r(F, p, p, @min(p, n), v.ptr, ldv, tau);
    }
    for (1..@max(l, 1)) |j| for (j + 1..l + 1) |i| B.set(i, j, 0);
    if (p > l) B.zero(l + 1, p, 1, n);
    if (wantq) {
        Q.zero(1, n, 1, n);
        for (1..n + 1) |i| Q.set(i, i, 1);
        lapmt(F, n, n, q, ldq, jpvt, tmp);
    }
    if (p >= l and n != l) {
        // `[S11 S12] = [0 T12] Z`
        try qr_small.gerq2(io, F, l, n, b.ptr, ldb, tau);
        qr_small.ormr2(F, false, true, m, n, l, b.ptr, ldb, tau, a.ptr, lda);
        if (wantq) qr_small.ormr2(F, false, true, n, n, l, b.ptr, ldb, tau, q.ptr, ldq);
        B.zero(1, l, 1, n - l);
        for (n - l + 1..n + 1) |j| for (j + l + 1 -| n..l + 1) |i| {
            if (i >= 1) B.set(i, j, 0);
        };
    }
    // `A11 P = U [T11; 0]` on the first `n - l` columns
    const nl = n - l;
    @memset(jpvt, 0);
    try pivoted(allocator, io, F, m, nl, a, lda, jpvt, tau);
    var k: usize = 0;
    for (1..@min(m, nl) + 1) |i| {
        if (@abs(A.get(i, i)) > tola) k += 1;
    }
    qr_small.orm2r(F, true, true, m, l, @min(m, nl), a.ptr, lda, tau, A.at(1, nl + 1), lda);
    if (wantu) {
        U.zero(1, m, 1, m);
        if (m > 1) for (1..@min(nl, m - 1) + 1) |j| for (j + 1..m + 1) |i| {
            U.set(i, j, A.get(i, j));
        };
        qr_small.org2r(F, m, m, @min(m, nl), u.ptr, ldu, tau);
    }
    if (wantq) lapmt(F, n, nl, q, ldq, jpvt, tmp);
    for (1..@max(k, 1)) |j| for (j + 1..k + 1) |i| A.set(i, j, 0);
    if (m > k) A.zero(k + 1, m, 1, nl);
    if (nl > k) {
        // `[T11 T12] = [0 T12] Z1`
        try qr_small.gerq2(io, F, k, nl, a.ptr, lda, tau);
        if (wantq) qr_small.ormr2(F, false, true, n, nl, k, a.ptr, lda, tau, q.ptr, ldq);
        A.zero(1, k, 1, nl - k);
        for (nl - k + 1..nl + 1) |j| for (j + l + k + 1 -| n..k + 1) |i| {
            if (i >= 1) A.set(i, j, 0);
        };
    }
    if (m > k) {
        // `A23 = U2 [T23; 0]`
        try qr_small.geqr2(io, F, m - k, l, A.at(k + 1, nl + 1), lda, tau);
        if (wantu) qr_small.orm2r(F, false, false, m, m - k, @min(m - k, l), A.at(k + 1, nl + 1), lda, tau, U.at(1, k + 1), ldu);
        for (nl + 1..n + 1) |j| for (@min(j + k + l + 1 -| n, m + 1)..m + 1) |i| {
            if (i >= 1) A.set(i, j, 0);
        };
    }
    return .{ .k = k, .l = l };
}

/// `geqp3` with every column free, its checks met here.
fn pivoted(al: Allocator, io: Io, comptime F: type, m: usize, n: usize, a: []F, lda: usize, jpvt: []usize, tau: []F) Ggsvp3Error!void {
    qr_pivot.geqp3(al, io, F, m, n, a, lda, jpvt[0..n], tau) catch |e| switch (e) {
        error.OutOfMemory, error.Canceled => |x| return x,
        error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
    };
}

/// `DLAPMT` forward: column `j` of `X` (`m x n`) becomes its column
/// `perm[j]` (0-based), through `tmp` (`m n`).
fn lapmt(comptime F: type, m: usize, n: usize, x: []F, ldx: usize, perm: []const usize, tmp: []F) void {
    for (0..n) |j| @memcpy(tmp[j * m ..][0..m], x[j * ldx ..][0..m]);
    for (0..n) |j| @memcpy(x[j * ldx ..][0..m], tmp[perm[j] * m ..][0..m]);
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

        /// Rows `r0..r1` of columns `c0..c1`, inclusive.
        fn zero(g: @This(), r0: usize, r1: usize, c0: usize, c1: usize) void {
            if (r1 < r0 or c1 < c0) return;
            for (c0..c1 + 1) |j| for (r0..r1 + 1) |i| g.set(i, j, 0);
        }
    };
}
