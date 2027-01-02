//! `xGGSVP3`: unitary preprocessing of `(A, B)` for the generalized SVD,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dggsvp3.f`, `zggsvp3.f`,
//! `dlapmt.f`, OpenBLAS v0.3.34-317; modified BSD), over `geqp3` and, real,
//! the unblocked QR and RQ steps of `qr_small.zig`, complex their blocked
//! counterparts (`geqrf`, `orgqr`, `ormqr`, `gerqf`, `ormrq`), the same
//! factorizations. The reference's 1-based indices are kept. For `ggsvd3`
//! (#1000, #1001, #1004).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const qr_pivot = @import("qr_pivot.zig");
const qr_small = @import("qr_small.zig");
const qr = @import("qr.zig");
const rq = @import("rq.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;

/// `ggsvp3`'s `K` and `L`: the effective ranks it found.
pub const Ranks = struct { k: usize, l: usize };

/// What `ggsvp3` returns: a slice too short or a leading dimension too
/// small; the allocator's and cancellation.
pub const Ggsvp3Error = interface.ShapeError || ops.Error;

/// `?GGSVP3`: `Uᴴ A Q` and `Vᴴ B Q` (`A` `m x n`, `B` `p x n`, both
/// overwritten) into the form `tgsja` takes: `B`'s first `l` rows' last `l`
/// columns upper triangular and the rest zero, `A`'s first `k` rows' last
/// `n - l` columns `[0 R11]` with `R11` upper triangular and its next rows'
/// last `l` columns upper triangular, `k + l` the numerical rank of `[A;
/// B]` by `tola` and `tolb`. `U` (`m x m`), `V` (`p x p`), `Q` (`n x n`)
/// are formed as `wantu`, `wantv`, `wantq` ask.
pub fn ggsvp3(allocator: Allocator, io: Io, comptime T: type, wantu: bool, wantv: bool, wantq: bool, m: usize, p: usize, n: usize, a: []T, lda: usize, b: []T, ldb: usize, tola: Float(T), tolb: Float(T), u: []T, ldu: usize, v: []T, ldv: usize, q: []T, ldq: usize) Ggsvp3Error!Ranks {
    comptime ops.requireFloat(T, "ggsvp3");
    try util.holds(a.len, m, n, lda);
    try util.holds(b.len, p, n, ldb);
    if (wantu) try util.holds(u.len, m, m, ldu);
    if (wantv) try util.holds(v.len, p, p, ldv);
    if (wantq) try util.holds(q.len, n, n, ldq);
    const A = Grid(T){ .x = a, .ld = lda };
    const B = Grid(T){ .x = b, .ld = ldb };
    const U = Grid(T){ .x = u, .ld = ldu };
    const V = Grid(T){ .x = v, .ld = ldv };
    const Q = Grid(T){ .x = q, .ld = ldq };
    const st: Steps(T) = .{ .al = allocator, .io = io };
    const zero = ops.zero(T);
    const most = @max(m, n, p, 1);
    const tau = try allocator.alloc(T, most);
    defer allocator.free(tau);
    const jpvt = try allocator.alloc(usize, @max(n, 1));
    defer allocator.free(jpvt);
    const tmp = try allocator.alloc(T, @max(m, n, 1) * @max(n, 1));
    defer allocator.free(tmp);
    // `B P = V [S11; 0]`, `A := A P`
    @memset(jpvt, 0);
    try pivoted(allocator, io, T, p, n, b, ldb, jpvt, tau);
    lapmt(T, m, n, a, lda, jpvt, tmp);
    var l: usize = 0;
    for (1..@min(p, n) + 1) |i| {
        if (ops.abs(T, B.get(i, i)) > tolb) l += 1;
    }
    if (wantv) {
        V.zero(1, p, 1, p);
        if (p > 1) for (1..@min(n, p - 1) + 1) |j| for (j + 1..p + 1) |i| {
            V.set(i, j, B.get(i, j));
        };
        try st.org2r(p, p, @min(p, n), v.ptr, ldv, tau);
    }
    for (1..@max(l, 1)) |j| for (j + 1..l + 1) |i| B.set(i, j, zero);
    if (p > l) B.zero(l + 1, p, 1, n);
    if (wantq) {
        Q.zero(1, n, 1, n);
        for (1..n + 1) |i| Q.set(i, i, ops.one(T));
        lapmt(T, n, n, q, ldq, jpvt, tmp);
    }
    if (p >= l and n != l) {
        // `[S11 S12] = [0 T12] Z`
        try st.gerq2(l, n, b.ptr, ldb, tau);
        try st.ormr2(m, n, l, b.ptr, ldb, tau, a.ptr, lda);
        if (wantq) try st.ormr2(n, n, l, b.ptr, ldb, tau, q.ptr, ldq);
        B.zero(1, l, 1, n - l);
        for (n - l + 1..n + 1) |j| for (j + l + 1 -| n..l + 1) |i| {
            if (i >= 1) B.set(i, j, zero);
        };
    }
    // `A11 P = U [T11; 0]` on the first `n - l` columns
    const nl = n - l;
    @memset(jpvt, 0);
    try pivoted(allocator, io, T, m, nl, a, lda, jpvt, tau);
    var k: usize = 0;
    for (1..@min(m, nl) + 1) |i| {
        if (ops.abs(T, A.get(i, i)) > tola) k += 1;
    }
    try st.orm2r(true, true, m, l, @min(m, nl), a.ptr, lda, tau, A.at(1, nl + 1), lda);
    if (wantu) {
        U.zero(1, m, 1, m);
        if (m > 1) for (1..@min(nl, m - 1) + 1) |j| for (j + 1..m + 1) |i| {
            U.set(i, j, A.get(i, j));
        };
        try st.org2r(m, m, @min(m, nl), u.ptr, ldu, tau);
    }
    if (wantq) lapmt(T, n, nl, q, ldq, jpvt, tmp);
    for (1..@max(k, 1)) |j| for (j + 1..k + 1) |i| A.set(i, j, zero);
    if (m > k) A.zero(k + 1, m, 1, nl);
    if (nl > k) {
        // `[T11 T12] = [0 T12] Z1`
        try st.gerq2(k, nl, a.ptr, lda, tau);
        if (wantq) try st.ormr2(n, nl, k, a.ptr, lda, tau, q.ptr, ldq);
        A.zero(1, k, 1, nl - k);
        for (nl - k + 1..nl + 1) |j| for (j + l + k + 1 -| n..k + 1) |i| {
            if (i >= 1) A.set(i, j, zero);
        };
    }
    if (m > k) {
        // `A23 = U2 [T23; 0]`
        try st.geqr2(m - k, l, A.at(k + 1, nl + 1), lda, tau);
        if (wantu) try st.orm2r(false, false, m, m - k, @min(m - k, l), A.at(k + 1, nl + 1), lda, tau, U.at(1, k + 1), ldu);
        for (nl + 1..n + 1) |j| for (@min(j + k + l + 1 -| n, m + 1)..m + 1) |i| {
            if (i >= 1) A.set(i, j, zero);
        };
    }
    if (comptime isComplex(T)) {
        // `tgsja` reads these diagonals as real, as the reference's unblocked
        // `ZGERQ2` and `ZGEQR2` leave them; the blocked steps here need not
        for (1..l + 1) |i| realDiagonal(T, B, i, nl + i, n, V, i, wantv, p);
        for (1..@min(l, m -| k) + 1) |i| realDiagonal(T, A, k + i, nl + i, n, U, k + i, wantu, m);
    }
    return .{ .k = k, .l = l };
}

/// `M(r, c)` made real and nonnegative: row `r` from column `c` on times
/// its phase's conjugate, column `wc` of `W` (`rows` long) times the phase.
fn realDiagonal(comptime T: type, mm: Grid(T), r: usize, c: usize, n: usize, w: Grid(T), wc: usize, want: bool, rows: usize) void {
    const d = mm.get(r, c);
    const ad = ops.abs(T, d);
    if (ad == 0) return;
    const ph = ops.mulReal(T, d, 1 / ad);
    for (c..n + 1) |j| mm.set(r, j, ops.mul(T, ops.conj(T, ph), mm.get(r, j)));
    mm.set(r, c, ops.scalar(T, ad));
    if (want) for (1..rows + 1) |i| w.set(i, wc, ops.mul(T, w.get(i, wc), ph));
}

/// The reference's unblocked QR and RQ steps: `qr_small.zig`'s for real,
/// the blocked routines (the same reflections) for complex.
fn Steps(comptime T: type) type {
    return struct {
        al: Allocator,
        io: Io,

        const Self = @This();
        const complex = isComplex(T);

        /// The span of an `r x c` matrix at `x` with `ld`.
        fn span(x: [*]T, r: usize, c: usize, ld: usize) []T {
            return x[0..if (r == 0 or c == 0) 0 else (c - 1) * ld + r];
        }

        fn org2r(s: Self, m: usize, n: usize, k: usize, a: [*]T, lda: usize, tau: []const T) Ggsvp3Error!void {
            if (comptime !complex) return qr_small.org2r(T, m, n, k, a, lda, tau);
            qr.orgqr(s.al, s.io, T, m, n, k, span(a, m, n, lda), lda, tau) catch |e| return ops.narrow(Ggsvp3Error, e);
        }

        /// `C := op(Q) C` (`left`) or `C op(Q)`, `op` the adjoint with `trans`.
        fn orm2r(s: Self, left: bool, trans: bool, m: usize, n: usize, k: usize, a: [*]T, lda: usize, tau: []const T, c: [*]T, ldc: usize) Ggsvp3Error!void {
            if (comptime !complex) return qr_small.orm2r(T, left, trans, m, n, k, a, lda, tau, c, ldc);
            const nq = if (left) m else n;
            qr.ormqr(s.al, s.io, T, if (left) .l else .r, if (trans) .c else .n, m, n, k, span(a, nq, k, lda), lda, tau, span(c, m, n, ldc), ldc) catch |e| return ops.narrow(Ggsvp3Error, e);
        }

        fn gerq2(s: Self, m: usize, n: usize, a: [*]T, lda: usize, tau: []T) Ggsvp3Error!void {
            if (comptime !complex) return qr_small.gerq2(s.io, T, m, n, a, lda, tau);
            rq.gerqf(s.al, s.io, T, m, n, span(a, m, n, lda), lda, tau) catch |e| return ops.narrow(Ggsvp3Error, e);
        }

        /// `C := C Qᴴ` for `gerq2`'s `Q` (`k` rows of `a`, `n` columns).
        fn ormr2(s: Self, m: usize, n: usize, k: usize, a: [*]T, lda: usize, tau: []const T, c: [*]T, ldc: usize) Ggsvp3Error!void {
            if (comptime !complex) return qr_small.ormr2(T, false, true, m, n, k, a, lda, tau, c, ldc);
            rq.ormrq(s.al, s.io, T, .r, .c, m, n, k, span(a, k, n, lda), lda, tau, span(c, m, n, ldc), ldc) catch |e| return ops.narrow(Ggsvp3Error, e);
        }

        fn geqr2(s: Self, m: usize, n: usize, a: [*]T, lda: usize, tau: []T) Ggsvp3Error!void {
            if (comptime !complex) return qr_small.geqr2(s.io, T, m, n, a, lda, tau);
            qr.geqrf(s.al, s.io, T, m, n, span(a, m, n, lda), lda, tau) catch |e| return ops.narrow(Ggsvp3Error, e);
        }
    };
}

/// `geqp3` with every column free, its checks met here.
fn pivoted(al: Allocator, io: Io, comptime T: type, m: usize, n: usize, a: []T, lda: usize, jpvt: []usize, tau: []T) Ggsvp3Error!void {
    qr_pivot.geqp3(al, io, T, m, n, a, lda, jpvt[0..n], tau) catch |e| switch (e) {
        error.OutOfMemory, error.Canceled => |x| return x,
        error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
    };
}

/// `xLAPMT` forward: column `j` of `X` (`m x n`) becomes its column
/// `perm[j]` (0-based), through `tmp` (`m n`).
fn lapmt(comptime T: type, m: usize, n: usize, x: []T, ldx: usize, perm: []const usize, tmp: []T) void {
    for (0..n) |j| @memcpy(tmp[j * m ..][0..m], x[j * ldx ..][0..m]);
    for (0..n) |j| @memcpy(x[j * ldx ..][0..m], tmp[perm[j] * m ..][0..m]);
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

        /// Rows `r0..r1` of columns `c0..c1`, inclusive.
        fn zero(g: @This(), r0: usize, r1: usize, c0: usize, c1: usize) void {
            if (r1 < r0 or c1 < c0) return;
            for (c0..c1 + 1) |j| for (r0..r1 + 1) |i| g.set(i, j, ops.zero(T));
        }
    };
}
