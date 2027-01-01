//! LU, Cholesky and QR.

const sysinfo = @import("builtin");
const std = @import("std");
const mem = @import("../../../mem.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const blas = @import("../../kernels/blas/__root__.zig");
const ext = @import("../../kernels/blas/ext/interface.zig");
const l3 = @import("../../kernels/blas/blas3/core.zig");
const l2 = @import("../../kernels/blas/blas2/core.zig");
const l1 = @import("../../kernels/blas/blas1/interface/__root__.zig");
const lapack = @import("../../kernels/lapack/__root__.zig");
const vector = @import("../vector.zig");
const matrix = @import("../matrix/__root__.zig");
const ops = @import("../../kernels/lapack/ops.zig");

const View = matrix.View;
const ConstView = matrix.ConstView;
const Mat = matrix.Mat;
const isComplex = vector.isComplex;
const Real = vector.Real;
const eMul = matrix.eMul;
const eMulAdd = matrix.eMulAdd;

const util = @import("util.zig");
const ElementOf = util.ElementOf;
const Error = util.Error;
const constOf = util.constOf;
const copyOf = util.copyOf;
const narrow = util.narrow;

/// `lu`'s result, `P A = L U` for the `m` by `n` `A`, `getrf`'s factors.
pub fn Lu(comptime T: type) type {
    return struct {
        /// `L` below the diagonal (its unit diagonal implied), `U` on and
        /// above it.
        factors: Mat(T),
        /// Row `i` was interchanged with row `ipiv[i]`, for `i` from 0 up.
        ipiv: []usize,
        /// The first `i` with `U(i, i)` exactly 0; a singular matrix still
        /// factors completely (design.md, decision 5).
        zero_pivot: ?usize,

        const Self = @This();

        pub fn deinit(f: Self, allocator: Allocator) void {
            f.factors.deinit(allocator);
            allocator.free(f.ipiv);
        }

        /// `L`, `m` by `min(m, n)`, unit lower trapezoidal.
        pub fn l(f: Self, allocator: Allocator) Allocator.Error!Mat(T) {
            return lowerOf(T, allocator, f.factors);
        }

        /// `U`, `min(m, n)` by `n`, upper trapezoidal.
        pub fn u(f: Self, allocator: Allocator) Allocator.Error!Mat(T) {
            return upperOf(T, allocator, f.factors);
        }
    };
}

/// The unit lower trapezoidal `L` of packed LU factors.
fn lowerOf(comptime T: type, allocator: Allocator, factors: Mat(T)) Allocator.Error!Mat(T) {
    const k = @min(factors.rows, factors.cols);
    const r = try Mat(T).zeros(allocator, factors.rows, k);
    for (0..k) |j| {
        r.data[j + j * r.rows] = ops.one(T);
        for (j + 1..r.rows) |i| r.data[i + j * r.rows] = factors.at(i, j);
    }
    return r;
}

/// The upper trapezoidal `U` of packed LU factors.
fn upperOf(comptime T: type, allocator: Allocator, factors: Mat(T)) Allocator.Error!Mat(T) {
    const k = @min(factors.rows, factors.cols);
    const r = try Mat(T).zeros(allocator, k, factors.cols);
    for (0..r.cols) |j| for (0..@min(j + 1, k)) |i| {
        r.data[i + j * k] = factors.at(i, j);
    };
    return r;
}

/// `P A = L U` with partial pivoting (MATLAB's `lu`), by `getrf`.
pub fn lu(allocator: Allocator, io: Io, a: anytype) (Allocator.Error || Io.Cancelable)!Lu(ElementOf(@TypeOf(a))) {
    const T = ElementOf(@TypeOf(a));
    const ca = constOf(a);
    const k = @min(ca.rows, ca.cols);
    const f = try copyOf(T, allocator, ca);
    errdefer f.deinit(allocator);
    const ipiv = try allocator.alloc(usize, k);
    errdefer allocator.free(ipiv);
    const zero_pivot = lapack.getrf(allocator, io, T, ca.rows, ca.cols, f.data, @max(ca.rows, 1), ipiv) catch |e| return narrow(Error, e);
    return .{ .factors = f, .ipiv = ipiv, .zero_pivot = zero_pivot };
}

/// `luComplete`'s result, `P A Q = L U` for the `m` by `n` `A`,
/// `getrfComplete`'s factors.
pub fn LuComplete(comptime T: type) type {
    return struct {
        /// `L` below the diagonal (its unit diagonal implied), `U` on and
        /// above it.
        factors: Mat(T),
        /// `(P A)(i, :) = A(p[i], :)`, `m` long.
        p: []usize,
        /// `(A Q)(:, j) = A(:, q[j])`, `n` long.
        q: []usize,
        /// The pivots taken: past it, what was left was all below the
        /// smallest normal number.
        rank: usize,

        const Self = @This();

        pub fn deinit(f: Self, allocator: Allocator) void {
            f.factors.deinit(allocator);
            allocator.free(f.p);
            allocator.free(f.q);
        }

        /// `L`, `m` by `min(m, n)`, unit lower trapezoidal.
        pub fn l(f: Self, allocator: Allocator) Allocator.Error!Mat(T) {
            return lowerOf(T, allocator, f.factors);
        }

        /// `U`, `min(m, n)` by `n`, upper trapezoidal.
        pub fn u(f: Self, allocator: Allocator) Allocator.Error!Mat(T) {
            return upperOf(T, allocator, f.factors);
        }
    };
}

/// `P A Q = L U` with complete pivoting (Eigen's `FullPivLU`), by
/// `getrfComplete`, faer's: each pivot the largest of what is left, and
/// `rank` counts the pivots taken before all left was below the smallest
/// normal number. Slower than `lu` for large `A`; `svd` and `rank` judge
/// numerical rank better.
pub fn luComplete(allocator: Allocator, io: Io, a: anytype) (Allocator.Error || Io.Cancelable)!LuComplete(ElementOf(@TypeOf(a))) {
    const T = ElementOf(@TypeOf(a));
    const ca = constOf(a);
    const m = ca.rows;
    const n = ca.cols;
    const k = @min(m, n);
    const f = try copyOf(T, allocator, ca);
    errdefer f.deinit(allocator);
    const piv = try allocator.alloc(usize, 2 * k);
    defer allocator.free(piv);
    const r = lapack.getrfComplete(io, T, m, n, f.data, @max(m, 1), piv[0..k], piv[k..]) catch |e| return narrow(Error, e);
    const p = try allocator.alloc(usize, m);
    errdefer allocator.free(p);
    const q = try allocator.alloc(usize, n);
    errdefer allocator.free(q);
    // faer's `lu_in_place`: the interchanges applied in order
    for (p, 0..) |*v, i| v.* = i;
    for (q, 0..) |*v, j| v.* = j;
    for (0..k) |i| {
        mem.swap(usize, &p[i], &p[piv[i]]);
        mem.swap(usize, &q[i], &q[piv[k + i]]);
    }
    return .{ .factors = f, .p = p, .q = q, .rank = r };
}

pub const CholError = error{ NotSquare, NotPositiveDefinite } || Allocator.Error || Io.Cancelable;

/// The upper `R` with `A = Rᴴ R` (MATLAB's `chol`), by `potrf` on `a`'s
/// upper triangle (the lower is not read); zeros below the diagonal.
pub fn chol(allocator: Allocator, io: Io, a: anytype) CholError!Mat(ElementOf(@TypeOf(a))) {
    const T = ElementOf(@TypeOf(a));
    const ca = constOf(a);
    if (ca.rows != ca.cols) return error.NotSquare;
    const n = ca.rows;
    const r = try copyOf(T, allocator, ca);
    errdefer r.deinit(allocator);
    lapack.potrf(allocator, io, T, .u, n, r.data, @max(n, 1)) catch |e| return narrow(error{NotPositiveDefinite} || Error, e);
    for (0..n) |j| @memset(r.data[j * n + j + 1 .. (j + 1) * n], ops.zero(T));
    return r;
}

/// `qr`'s shapes for the `m` by `n` `A`, `k = min(m, n)`: `.economy` `Q` `m`
/// by `k` and `R` `k` by `n`; `.full` `Q` `m` by `m` and `R` `m` by `n`.
pub const QrMode = enum { economy, full };

/// `qr`'s result.
pub fn Qr(comptime T: type) type {
    return struct {
        /// Orthonormal columns.
        q: Mat(T),
        /// Upper trapezoidal.
        r: Mat(T),

        pub fn deinit(f: @This(), allocator: Allocator) void {
            f.q.deinit(allocator);
            f.r.deinit(allocator);
        }
    };
}

/// `A = Q R` (MATLAB's `qr`, unpivoted), by `geqrf` and `orgqr` (`ungqr`);
/// `R`'s diagonal keeps LAPACK's signs.
pub fn qr(allocator: Allocator, io: Io, a: anytype, mode: QrMode) (Allocator.Error || Io.Cancelable)!Qr(ElementOf(@TypeOf(a))) {
    const T = ElementOf(@TypeOf(a));
    const ca = constOf(a);
    const m = ca.rows;
    const n = ca.cols;
    const k = @min(m, n);
    const qc = if (mode == .full) m else k;
    const f = try copyOf(T, allocator, ca);
    defer f.deinit(allocator);
    const tau = try allocator.alloc(T, k);
    defer allocator.free(tau);
    const ld = @max(m, 1);
    lapack.geqrf(allocator, io, T, m, n, f.data, ld, tau) catch |e| return narrow(Error, e);
    const r = try Mat(T).zeros(allocator, qc, n);
    errdefer r.deinit(allocator);
    for (0..n) |j| for (0..@min(j + 1, k)) |i| {
        r.data[i + j * qc] = f.at(i, j);
    };
    const q = try Mat(T).zeros(allocator, m, qc);
    errdefer q.deinit(allocator);
    for (0..k) |j| @memcpy(q.data[j * m ..][0..m], f.data[j * m ..][0..m]);
    if (m > 0) lapack.orgqr(allocator, io, T, m, qc, k, q.data, ld, tau) catch |e| return narrow(Error, e);
    return .{ .q = q, .r = r };
}

/// `ldl`'s result, `Pᵀ A P = L D Lᴴ` for the Hermitian `n` by `n` `A`, `P =
/// I(:, perm)`.
pub fn Ldl(comptime T: type) type {
    return struct {
        /// Unit lower triangular.
        l: Mat(T),
        /// Hermitian block diagonal, of 1 by 1 and 2 by 2 blocks.
        d: Mat(T),
        /// `(Pᵀ A P)(i, j) = A(perm[i], perm[j])`.
        perm: []usize,
        /// The first row of the first block of `D` exactly 0; a singular
        /// matrix still factors completely, as `lu`'s.
        zero_pivot: ?usize,

        pub fn deinit(f: @This(), allocator: Allocator) void {
            f.l.deinit(allocator);
            f.d.deinit(allocator);
            allocator.free(f.perm);
        }
    };
}

pub const LdlError = error{NotSquare} || Allocator.Error || Io.Cancelable;

/// `Pᵀ A P = L D Lᴴ` (MATLAB's `[L, D, P] = ldl(A, "vector")`) by Bunch and
/// Kaufman's pivoting, `sytrf` (complex: `hetrf`) on `a`'s lower triangle
/// (the upper is not read). Each interchange `sytrf` makes at step `k` is
/// applied to the columns of `L` before `k`, so `L` is unit lower triangular.
pub fn ldl(allocator: Allocator, io: Io, a: anytype) LdlError!Ldl(ElementOf(@TypeOf(a))) {
    const T = ElementOf(@TypeOf(a));
    const ca = constOf(a);
    if (ca.rows != ca.cols) return error.NotSquare;
    const n = ca.rows;
    const f = try copyOf(T, allocator, ca);
    defer f.deinit(allocator);
    const ipiv = try allocator.alloc(lapack.Pivot, n);
    defer allocator.free(ipiv);
    const factor = if (comptime isComplex(T)) lapack.hetrf else lapack.sytrf;
    const zero_pivot = factor(allocator, io, T, .l, n, f.data, @max(n, 1), ipiv) catch |e| return narrow(Error, e);

    const l = try Mat(T).zeros(allocator, n, n);
    errdefer l.deinit(allocator);
    const d = try Mat(T).zeros(allocator, n, n);
    errdefer d.deinit(allocator);
    const perm = try allocator.alloc(usize, n);
    errdefer allocator.free(perm);
    for (perm, 0..) |*p, i| p.* = i;
    const swap = struct {
        fn rows(lm: Mat(T), pm: []usize, r: usize, s: usize, cols: usize) void {
            if (r == s) return;
            mem.swap(usize, &pm[r], &pm[s]);
            for (0..cols) |j| mem.swap(T, &lm.data[r + j * lm.rows], &lm.data[s + j * lm.rows]);
        }
    }.rows;
    var k: usize = 0;
    while (k < n) {
        const w: usize = if (ipiv[k].block == .one) 1 else 2;
        // a 2 by 2 block swaps its second row
        swap(l, perm, k + w - 1, ipiv[k].row, k);
        for (k..k + w) |j| {
            l.data[j + j * n] = ops.one(T);
            for (k + w..n) |i| l.data[i + j * n] = f.at(i, j);
            for (k..k + w) |i| d.data[i + j * n] = if (i >= j) f.at(i, j) else ops.conj(T, f.at(j, i));
        }
        k += w;
    }
    return .{ .l = l, .d = d, .perm = perm, .zero_pivot = zero_pivot };
}
