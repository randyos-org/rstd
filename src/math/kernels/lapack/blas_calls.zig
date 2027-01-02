//! The BLAS calls the LAPACK routines make, on `Mat` views and plain
//! pointers. Level 3 goes through the drivers on the interface's worker rule,
//! so Accelerate never runs it; level 1 and 2 through the public routines.
//! Every threaded call keeps the BLAS's rule: the same bits for any worker
//! count.

const std = @import("std");
const rstd = @import("rstd");
const blas = rstd.math.kernels.blas;
const l2 = @import("../blas/blas2/core.zig");
const l1 = @import("../blas/blas1/interface/__root__.zig");
const types = rstd.math.kernels.blas.types;
const driver = @import("../blas/blas3/driver/__root__.zig");
const threaded = @import("../blas/blas3/threaded.zig");
const ops = @import("ops.zig");
const interface = @import("interface.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Trans = types.Trans;
const Mat = ops.Mat;
const Error = ops.Error;
const scalar = ops.scalar;
const zero = ops.zero;
const add = ops.add;
const sub = ops.sub;
const mul = ops.mul;
const conj = ops.conj;
const mulReal = ops.mulReal;
const abs1 = ops.abs1;
const isZero = ops.isZero;
const narrow = ops.narrow;
const table = interface.table;

/// How a level-3 operand enters: as is, transposed, conjugated, or
/// conjugate transposed (real: `r` is `n`, `c` is `t`).
pub const Op = enum {
    n,
    t,
    r,
    c,

    fn transposed(op: Op) bool {
        return op == .t or op == .c;
    }

    /// Only for a complex `T`.
    fn conjugated(op: Op, comptime T: type) bool {
        return isComplex(T) and (op == .r or op == .c);
    }

    /// `n` or `r` by `conj`, `t` or `c` by `conj` and `transpose`.
    pub fn of(transpose: bool, conj_: bool) Op {
        return if (transpose) (if (conj_) .c else .t) else (if (conj_) .r else .n);
    }
};

/// `C := alpha op(A) op(B) + beta C`, `C` being `m x n`.
pub fn gemm(al: Allocator, io: Io, comptime T: type, ta: Op, tb: Op, alpha: T, a: Mat(T), b: Mat(T), beta: T, c: Mat(T)) Error!void {
    return gemmUpTo(al, io, T, ta, tb, alpha, a, b, beta, c, std.math.maxInt(u32));
}

/// `gemm` on at most `want` of its workers: for a task that shares them.
pub fn gemmUpTo(al: Allocator, io: Io, comptime T: type, ta: Op, tb: Op, alpha: T, a: Mat(T), b: Mat(T), beta: T, c: Mat(T), want: u32) Error!void {
    const k = if (ta.transposed()) a.rows else a.cols;
    if (c.rows == 0 or c.cols == 0) return;
    const w = @min(want, threaded.gemmWorkers(T, c.rows, c.cols, k));
    try driver.gemm(al, io, T, table(T), ta.transposed(), tb.transposed(), .of(ta.conjugated(T), tb.conjugated(T)), c.rows, c.cols, k, alpha, a.ptr, a.ld, b.ptr, b.ld, beta, c.ptr, c.ld, w);
}

/// The packing `gemm` takes on one worker for an `m x n` `C` at depth `k`,
/// in bytes, with a cache line of slack for each buffer and a tile.
pub fn gemmBytes(comptime T: type, m: usize, n: usize, k: usize) usize {
    const W = driver.Work(T);
    return W.total(W.lens(.of(T, table(T)), m, n, k, true)) * @sizeOf(T) + 3 * W.alignment;
}

/// `B := alpha op(A) B` (`solve`: `alpha op(A)⁻¹ B`) from the left, `A`
/// triangular.
pub fn tri(al: Allocator, io: Io, comptime T: type, comptime solve: bool, upper: bool, op: Op, unit: bool, alpha: T, a: Mat(T), b: Mat(T)) Error!void {
    if (b.rows == 0 or b.cols == 0) return;
    const w = threaded.triWorkers(T, b.rows, b.cols, b.rows);
    const f = if (solve) driver.trsm else driver.trmm;
    try f(al, io, T, table(T), true, upper, op.transposed(), op.conjugated(T), unit, b.rows, b.cols, alpha, a.ptr, a.ld, b.ptr, b.ld, w);
}

/// `B := alpha B op(A)` (`solve`: `alpha B op(A)⁻¹`) from the right, `A`
/// triangular.
pub fn triRight(al: Allocator, io: Io, comptime T: type, comptime solve: bool, upper: bool, op: Op, unit: bool, alpha: T, a: Mat(T), b: Mat(T)) Error!void {
    if (b.rows == 0 or b.cols == 0) return;
    const w = threaded.triWorkers(T, b.rows, b.cols, b.cols);
    const f = if (solve) driver.trsm else driver.trmm;
    try f(al, io, T, table(T), false, upper, op.transposed(), op.conjugated(T), unit, b.rows, b.cols, alpha, a.ptr, a.ld, b.ptr, b.ld, w);
}

/// The upper triangle of `C := alpha Aᴴ A + beta C` (real: `Aᵀ A`), `A`
/// being `k x n`, or with `upper` false the lower of `C := alpha A Aᴴ +
/// beta C`, `A` being `n x k` (`?SYRK`, `?HERK`); a complex diagonal comes
/// out real.
pub fn gram(al: Allocator, io: Io, comptime T: type, upper: bool, alpha: Float(T), a: Mat(T), beta: Float(T), c: Mat(T)) Error!void {
    const n = if (upper) a.cols else a.rows;
    const k = if (upper) a.rows else a.cols;
    if (n == 0) return;
    const w = threaded.syrkWorkers(T, false, n, k);
    try driver.syrk(al, io, T, table(T), comptime isComplex(T), upper, upper, n, k, scalar(T, alpha), a.ptr, a.ld, null, 0, scalar(T, beta), c.ptr, c.ld, w);
}

/// `y := alpha op(A) x + beta y` (`l2.gemvBetween`; `trans` as its letters),
/// `A` being `m x n`. Unlike `gemv`, `y` is scaled by `beta` even for an
/// empty product.
pub fn gemv(al: Allocator, io: Io, comptime T: type, trans: Trans, alpha: T, a: Mat(T), x: [*]T, incx: usize, beta: T, y: [*]T, incy: usize) Error!void {
    return gemvAs(l2.gemvBetween, al, io, T, trans, alpha, a, x, incx, beta, y, incy);
}

/// `gemv` between a routine's own updates (`sytrf`'s): on rstd's kernels
/// (`l2.gemvKept`) but for `f32`, whose Accelerate `gemv` still won there
/// (n = 128 on the M6: `sytrf` 1.6 times rstd's; issue #1120).
pub fn gemvKept(al: Allocator, io: Io, comptime T: type, trans: Trans, alpha: T, a: Mat(T), x: [*]T, incx: usize, beta: T, y: [*]T, incy: usize) Error!void {
    return gemvAs(if (T == f32) l2.gemvBetween else l2.gemvKept, al, io, T, trans, alpha, a, x, incx, beta, y, incy);
}

fn gemvAs(comptime f: anytype, al: Allocator, io: Io, comptime T: type, trans: Trans, alpha: T, a: Mat(T), x: [*]T, incx: usize, beta: T, y: [*]T, incy: usize) Error!void {
    const leny = if (trans.transposed()) a.cols else a.rows;
    if (a.rows == 0 or a.cols == 0) {
        for (0..leny) |i| y[i * incy] = if (isZero(T, beta)) zero(T) else mul(T, beta, y[i * incy]);
        return;
    }
    const t: Trans = if (comptime isComplex(T)) trans else switch (trans) {
        .n, .r, .o, .s => .n,
        .t, .c, .u, .d => .t,
    };
    f(al, io, T, t, @intCast(a.rows), @intCast(a.cols), alpha, a.ptr, @intCast(a.ld), x, @intCast(incx), beta, y, @intCast(incy)) catch |e| return narrow(Error, e);
}

/// `A += alpha x yᵀ` (`l2.ger`), unconjugated.
pub fn ger(al: Allocator, io: Io, comptime T: type, alpha: T, x: [*]T, incx: usize, y: [*]T, incy: usize, a: Mat(T)) Error!void {
    if (a.rows == 0 or a.cols == 0) return;
    l2.ger(al, io, T, @intCast(a.rows), @intCast(a.cols), alpha, x, @intCast(incx), y, @intCast(incy), a.ptr, @intCast(a.ld)) catch |e| return narrow(Error, e);
}

/// `A += alpha x yᴴ` (`l2.gerc`; real: `ger`).
pub fn gerc(al: Allocator, io: Io, comptime T: type, alpha: T, x: [*]T, incx: usize, y: [*]T, incy: usize, a: Mat(T)) Error!void {
    if (a.rows == 0 or a.cols == 0) return;
    const f = if (comptime isComplex(T)) l2.gerc else l2.ger;
    f(al, io, T, @intCast(a.rows), @intCast(a.cols), alpha, x, @intCast(incx), y, @intCast(incy), a.ptr, @intCast(a.ld)) catch |e| return narrow(Error, e);
}

/// `‖x‖₂` (`l1.nrm2`).
pub fn nrm2(io: Io, comptime T: type, n: usize, x: [*]T, inc: usize) Float(T) {
    if (n == 0) return 0;
    return l1.nrm2(io, T, @intCast(n), x, @intCast(inc)) catch |e| switch (e) {
        // serial, and the extent was checked by the caller
        error.Canceled, error.InvalidIncx, error.InvalidIncy => unreachable,
    };
}

/// `?SCAL` (`?DSCAL` for complex) by a real `s`.
pub fn scal(io: Io, comptime T: type, n: usize, s: Float(T), x: [*]T, inc: usize) Error!void {
    if (n == 0) return;
    const r = if (comptime isComplex(T)) l1.scalReal(io, T, @intCast(n), s, x, @intCast(inc)) else l1.scal(io, T, @intCast(n), s, x, @intCast(inc));
    r catch |e| return narrow(Error, e);
}

/// `?SCAL` by a complex `s`.
pub fn scalComplex(io: Io, comptime T: type, n: usize, s: T, x: [*]T, inc: usize) Error!void {
    if (n == 0) return;
    l1.scal(io, T, @intCast(n), s, x, @intCast(inc)) catch |e| return narrow(Error, e);
}

/// `?AXPY`.
pub fn axpy(io: Io, comptime T: type, n: usize, alpha: T, x: [*]const T, incx: usize, y: [*]T, incy: usize) Error!void {
    if (n == 0) return;
    l1.axpy(io, T, @intCast(n), alpha, @constCast(x), @intCast(incx), y, @intCast(incy)) catch |e| return narrow(Error, e);
}

/// `?DOT`, `?DOTU`, or with `conj_` `?DOTC` (`conj(x)ᵀ y`).
pub fn dot(io: Io, comptime T: type, conj_: bool, n: usize, x: [*]const T, incx: usize, y: [*]const T, incy: usize) Error!T {
    if (n == 0) return zero(T);
    const r = if (comptime isComplex(T)) (if (conj_) l1.dotc(io, T, @intCast(n), @constCast(x), @intCast(incx), @constCast(y), @intCast(incy)) else l1.dot(io, T, @intCast(n), @constCast(x), @intCast(incx), @constCast(y), @intCast(incy))) else l1.dot(io, T, @intCast(n), @constCast(x), @intCast(incx), @constCast(y), @intCast(incy));
    return r catch |e| return narrow(Error, e);
}

/// The first index of the largest `abs1` (`I?AMAX`); NaN is passed over.
pub fn iamax(comptime T: type, n: usize, x: [*]const T, inc: usize) usize {
    var best: usize = 0;
    var m: Float(T) = -1;
    for (0..n) |i| {
        const v = abs1(T, x[i * inc]);
        if (v > m) {
            m = v;
            best = i;
        }
    }
    return best;
}

/// `?SWAP` through rstd's BLAS.
pub fn swap(io: Io, comptime T: type, n: usize, x: [*]T, incx: usize, y: [*]T, incy: usize) Error!void {
    if (n == 0) return;
    l1.swap(io, T, @intCast(n), x, @intCast(incx), y, @intCast(incy)) catch |e| return narrow(Error, e);
}

/// `DROT` through rstd's BLAS.
pub fn rot(io: Io, comptime F: type, n: usize, x: [*]F, incx: usize, y: [*]F, incy: usize, c: F, s: F) Error!void {
    if (n == 0) return;
    l1.rot(io, F, @intCast(n), x, @intCast(incx), y, @intCast(incy), c, s) catch |e| return narrow(Error, e);
}

/// `ZROT` (`zrot.f`): `x := c x + s y`, `y := c y - conj(s) x`, `c` real.
pub fn zrot(comptime T: type, n: usize, x: [*]T, incx: usize, y: [*]T, incy: usize, c: Float(T), s: T) void {
    for (0..n) |i| {
        const xi = x[i * incx];
        const yi = y[i * incy];
        x[i * incx] = add(T, mulReal(T, xi, c), mul(T, s, yi));
        y[i * incy] = sub(T, mulReal(T, yi, c), mul(T, conj(T, s), xi));
    }
}

/// `?TBSV` through rstd's BLAS: `op(A) x = b` for the band triangle with
/// `k` off-diagonals in band storage `a`.
pub fn tbsv(al: Allocator, io: Io, comptime T: type, upper: bool, op: Trans, unit: bool, n: usize, k: usize, a: [*]const T, lda: usize, x: [*]T, incx: usize) Error!void {
    if (n == 0) return;
    l2.tbsv(al, io, T, if (upper) .u else .l, op, if (unit) .u else .n, @intCast(n), @intCast(k), @constCast(a), @intCast(lda), x, @intCast(incx)) catch |e| return narrow(Error, e);
}

/// `?TPSV` through rstd's BLAS: `op(A) x = b` for the packed triangle `ap`.
pub fn tpsv(al: Allocator, io: Io, comptime T: type, upper: bool, op: Trans, unit: bool, n: usize, ap: [*]const T, x: [*]T) Error!void {
    if (n == 0) return;
    l2.tpsv(al, io, T, if (upper) .u else .l, op, if (unit) .u else .n, @intCast(n), @constCast(ap), x, 1) catch |e| return narrow(Error, e);
}

/// `A := alpha x xᴴ + A` for the packed Hermitian (real: symmetric) `ap`
/// (`?SPR`, `?HPR`).
pub fn packedRank1(al: Allocator, io: Io, comptime T: type, upper: bool, n: usize, alpha: Float(T), x: [*]T, ap: [*]T) Error!void {
    if (n == 0) return;
    const u: types.Uplo = if (upper) .u else .l;
    if (comptime isComplex(T)) {
        l2.hpr(al, io, T, u, @intCast(n), alpha, x, 1, ap) catch |e| return narrow(Error, e);
    } else {
        l2.spr(al, io, T, u, @intCast(n), alpha, x, 1, ap) catch |e| return narrow(Error, e);
    }
}

/// `?TRSV` through rstd's BLAS.
pub fn trsv(al: Allocator, io: Io, comptime T: type, upper: bool, op: Trans, unit: bool, n: usize, a: [*]const T, lda: usize, x: [*]T) Error!void {
    l2.trsv(al, io, T, if (upper) .u else .l, op, if (unit) .u else .n, @intCast(n), @constCast(a), @intCast(lda), x, 1) catch |e| return narrow(Error, e);
}

/// `y := alpha S x` for the `n x n` symmetric (complex: Hermitian) `S` whose
/// upper or lower triangle is `a` (`?SYMV`, `?HEMV` with `beta` 0).
pub fn symv(al: Allocator, io: Io, comptime T: type, upper: bool, alpha: T, a: Mat(T), x: [*]T, y: [*]T) Error!void {
    return symvAs(al, io, T, isComplex(T), upper, alpha, a, x, y);
}

/// `symv`, a complex `S` Hermitian for `herm`, else complex symmetric.
pub fn symvAs(al: Allocator, io: Io, comptime T: type, comptime herm: bool, upper: bool, alpha: T, a: Mat(T), x: [*]T, y: [*]T) Error!void {
    const n: isize = @intCast(a.rows);
    if (n == 0) return;
    const uplo: types.Uplo = if (upper) .u else .l;
    const r = if (comptime herm and isComplex(T)) l2.hemv(al, io, T, uplo, n, alpha, a.ptr, @intCast(a.ld), x, 1, zero(T), y, 1) else l2.symv(al, io, T, uplo, n, alpha, a.ptr, @intCast(a.ld), x, 1, zero(T), y, 1);
    r catch |e| return narrow(Error, e);
}

/// The upper or lower triangle of `C -= A Bᴴ + B Aᴴ` (`?SYR2K`, `?HER2K`
/// `N` with `alpha` -1, `beta` 1), `A` and `B` being `n x k`.
pub fn rank2k(al: Allocator, io: Io, comptime T: type, upper: bool, a: Mat(T), b: Mat(T), c: Mat(T)) Error!void {
    const n = c.rows;
    if (n == 0 or a.cols == 0) return;
    const w = threaded.syrkWorkers(T, true, n, a.cols);
    try driver.syrk(al, io, T, table(T), comptime isComplex(T), upper, false, n, a.cols, scalar(T, -1), a.ptr, a.ld, b.ptr, b.ld, scalar(T, 1), c.ptr, c.ld, w);
}
