//! Triangular inverse, `U Uᴴ` and `Lᴴ L`, and triangular solves: OpenBLAS
//! v0.3.34-317's `interface/lapack/trtri.c`, `trti2.c`, `lauum.c`,
//! `lauu2.c`, `trtrs.c` and their `z` forms over `lapack/trtri/` and the
//! rest, with Reference-LAPACK's semantics (`lapack-netlib/SRC/`).
//! Departures and threading: design.md's LAPACK section.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const driver = @import("../blas/blas3/driver/__root__.zig");
const threaded = @import("../blas/blas3/threaded.zig");
const threading = @import("../blas/threading/__root__.zig");
const triangular = @import("../blas/blas2/triangular.zig");
const level2 = @import("../blas/blas2/ops.zig");
const sym = @import("../blas/blas2/symmetric.zig");
const portable = @import("../blas/portable.zig");
const accel = @import("../blas/apple_accel/__root__.zig");
const Vtable = rstd.math.kernels.blas.Vtable;
const ops = @import("ops.zig");
const interface = @import("interface.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Uplo = types.Uplo;
const Diag = types.Diag;
const Trans = types.Trans;
const Float = types.Float;
const BlasLong = types.BlasLong;
const isComplex = types.isComplex;
const scalar = ops.scalar;
const add = ops.add;
const mul = ops.mul;
const conj = ops.conj;

/// What `trti2` and `lauu2` return: a reversed `uplo`, a slice too short or
/// a leading dimension too small.
pub const ArgError = interface.TriangleError;
/// What `lauum` returns: `ArgError`, and the allocator's and cancellation.
pub const LauumError = ArgError || Allocator.Error || Io.Cancelable;
/// What `trtri` returns: `Singular` for a zero on the diagonal.
pub const TrtriError = LauumError || interface.SingularError;
/// What `trtrs` returns: `Singular` for a zero on the diagonal, a `trans`
/// it does not take, and `TrtriError`'s others.
pub const TrtrsError = TrtriError || interface.TransError;

// ---- trtri, trti2 ----------------------------------------------------------------

/// `?TRTRI`: `A^-1` of the `uplo` triangular `n x n` `A`, in place. A unit
/// `diag` is taken as ones and never read or written; the other triangle is
/// never read.
///
/// For a non-unit `diag`, a zero on the diagonal returns `error.Singular`
/// before `A` is touched.
pub fn trtri(allocator: Allocator, io: Io, comptime T: type, uplo: Uplo, diag: Diag, n: usize, a: []T, lda: usize) TrtriError!void {
    comptime ops.requireFloat(T, "trtri");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    if (n == 0) return;
    if (diag == .n and firstZero(T, n, a.ptr, lda) != null) return error.Singular;
    // its `INFO` is 0: the arguments and the diagonal are checked
    if (accel.trtri(T, uplo, diag, @intCast(n), a.ptr, @intCast(lda)) != null) return;
    return inverse(allocator, io, T, uplo == .u, diag == .u, n, a.ptr, lda, interface.threads(.trtri, T, n));
}

/// `trtri`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn trtriWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, diag: Diag, n: usize, a: []T, lda: usize) TrtriError!void {
    return trtri(cache.allocator(), io, T, uplo, diag, n, a, lda);
}

/// `?TRTI2`: `trtri` unblocked (`trti2_U.c` and the rest, as loops). No
/// singularity check, as in the reference: a zero on the diagonal divides.
pub fn trti2(comptime T: type, uplo: Uplo, diag: Diag, n: usize, a: []T, lda: usize) ArgError!void {
    comptime ops.requireFloat(T, "trti2");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    if (n == 0) return;
    unblockedInverse(T, uplo == .u, diag == .u, n, a.ptr, lda);
}

/// The first zero on the diagonal of the `n x n` `a` (0-based), or null.
pub fn firstZero(comptime T: type, n: usize, a: [*]const T, lda: usize) ?usize {
    for (0..n) |i| if (ops.isZero(T, a[i * (lda + 1)])) return i;
    return null;
}

/// `trtri`'s algorithm: with `want` (`interface.threads`), the parallel one on
/// up to that many workers, else the single one.
pub fn inverse(allocator: Allocator, io: Io, comptime T: type, upper: bool, unit: bool, n: usize, a: [*]T, lda: usize, want: ?u32) driver.Error!void {
    const vt = interface.table(T);
    const blk = driver.Blocking.of(T, vt);
    if (want) |w| return inverseParallel(allocator, io, T, vt, upper, unit, interface.dtbOf(vt), blk.q, n, a, lda, w);
    return inverseSingle(allocator, io, T, vt, upper, unit, blk.q, n, a, lda);
}

/// `trtri_U_single.c` and `trtri_L_single.c`: `trti2` up to `Q` (lower: below
/// it), else blocks of `Q`, left to right (lower: right to left), each with
/// its off-diagonal block multiplied by the inverse already made and solved
/// by its own diagonal block (`TRMM_LN*`, `TRSM_RN*` with -1), then
/// inverted.
fn inverseSingle(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, upper: bool, unit: bool, q: usize, n: usize, a: [*]T, lda: usize) driver.Error!void {
    if (if (upper) n <= q else n < q) return unblockedInverse(T, upper, unit, n, a, lda);
    const one = scalar(T, 1);
    const minus = scalar(T, -1);
    // upper from the first block, lower from the last
    var j: usize = if (upper) 0 else (n - 1) / q * q;
    while (true) {
        const jb = @min(n - j, q);
        const d = a + j * (lda + 1);
        if (upper) {
            if (j > 0) {
                const b = a + j * lda;
                try driver.trmm(allocator, io, T, vt, true, true, false, false, unit, j, jb, one, a, lda, b, lda, 1);
                try driver.trsm(allocator, io, T, vt, false, true, false, false, unit, j, jb, minus, d, lda, b, lda, 1);
            }
        } else {
            const m = n - j - jb;
            if (m > 0) {
                const b = d + jb;
                try driver.trmm(allocator, io, T, vt, true, false, false, false, unit, m, jb, one, b + jb * lda, lda, b, lda, 1);
                try driver.trsm(allocator, io, T, vt, false, false, false, false, unit, m, jb, minus, d, lda, b, lda, 1);
            }
        }
        unblockedInverse(T, upper, unit, jb, d, lda);
        if (upper) {
            j += jb;
            if (j >= n) return;
        } else {
            if (j == 0) return;
            j -= q;
        }
    }
}

/// `inverseParallel`'s workers for an `m x n x k` call: `want`, at most one per
/// `trtri_grain`. All `want` ran order 128 complex at 0.81 to 0.84 of OpenBLAS
/// on the M6's 12, its efficiency cores among them; `teamCrew`'s four lost a
/// fifth on its Linux VM's 6 (#1486).
fn inner(comptime T: type, want: u32, mnk: []const u64) u32 {
    return threading.crew(T, want, threading.trtri_grain, threading.product(mnk));
}

/// `trtri_U_parallel.c` and `trtri_L_parallel.c`: `trti2` up to
/// `dtb_entries`, else blocks of `Q`, or a quarter of `n` below `4 * Q`.
/// Each block's off-diagonal part is solved by its diagonal block (with
/// -1), that block inverted recursively, then the rest updated and
/// multiplied by it (`GEMM_NN`, `TRMM_LN*`), each on up to `want` workers
/// (`inner`).
fn inverseParallel(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, upper: bool, unit: bool, dtb: usize, q: usize, n: usize, a: [*]T, lda: usize, want: u32) driver.Error!void {
    if (n <= dtb) return unblockedInverse(T, upper, unit, n, a, lda);
    const blocking = if (n < 4 * q) (n + 3) / 4 else q;
    const one = scalar(T, 1);
    const minus = scalar(T, -1);
    var i: usize = if (upper) 0 else (n - 1) / blocking * blocking;
    while (true) {
        const bk = @min(n - i, blocking);
        const d = a + i * (lda + 1);
        if (upper) {
            const rest = n - i - bk;
            if (i > 0) try driver.trsm(allocator, io, T, vt, false, true, false, false, unit, i, bk, minus, d, lda, a + i * lda, lda, inner(T, want, &.{ i, bk, bk }));
            try inverseParallel(allocator, io, T, vt, upper, unit, dtb, q, bk, d, lda, want);
            if (rest > 0) {
                const b = d + bk * lda;
                if (i > 0) try driver.gemm(allocator, io, T, vt, false, false, .n, i, rest, bk, one, a + i * lda, lda, b, lda, one, a + (i + bk) * lda, lda, inner(T, want, &.{ i, rest, bk }));
                try driver.trmm(allocator, io, T, vt, true, true, false, false, unit, bk, rest, one, d, lda, b, lda, inner(T, want, &.{ bk, rest, bk }));
            }
        } else {
            const m = n - bk - i;
            if (m > 0) try driver.trsm(allocator, io, T, vt, false, false, false, false, unit, m, bk, minus, d, lda, d + bk, lda, inner(T, want, &.{ m, bk, bk }));
            try inverseParallel(allocator, io, T, vt, upper, unit, dtb, q, bk, d, lda, want);
            if (i > 0) {
                if (m > 0) try driver.gemm(allocator, io, T, vt, false, false, .n, m, i, bk, one, d + bk, lda, a + i, lda, one, a + i + bk, lda, inner(T, want, &.{ m, i, bk }));
                try driver.trmm(allocator, io, T, vt, true, false, false, false, unit, bk, i, one, d, lda, a + i, lda, inner(T, want, &.{ bk, i, bk }));
            }
        }
        if (upper) {
            i += bk;
            if (i >= n) return;
        } else {
            if (i == 0) return;
            i -= blocking;
        }
    }
}

/// `trti2_U.c`, `trti2_L.c`, `ztrti2_U.c`, `ztrti2_L.c`: column by column
/// (upper left to right, lower right to left), the diagonal element
/// inverted, then the column below (upper: above) it multiplied by the
/// inverse already made (`TRMV_N*`) and by `-1 / A(j, j)` (`SCAL_K`).
/// `c`: `TRMV`'s column updates by the `axpy` kernel, as `ztrmv_U.c` and
/// `ztrmv_L.c` (`AXPYU_K`): `trtri` at n = 64 1.4 times the loop's on the M6,
/// where `z`'s loop stayed 5 % ahead (issue #1120).
pub fn unblockedInverse(comptime T: type, upper: bool, unit: bool, n: usize, a: [*]T, lda: usize) void {
    for (0..n) |jj| {
        const j = if (upper) jj else n - 1 - jj;
        const dj = &a[j * (lda + 1)];
        const ajj: T = if (unit) scalar(T, 1) else recip(T, dj.*);
        if (!unit) dj.* = ajj;
        const x = a + j * lda;
        const s = ops.neg(T, ajj);
        if (upper) {
            // `x := U(:j, :j) x`, a column at a time, as `xTRMV`
            for (0..j) |k| {
                const t = x[k];
                const col = a + k * lda;
                axpy(T, k, t, col, x);
                if (!unit) x[k] = mul(T, t, col[k]);
            }
            for (0..j) |i| x[i] = mul(T, s, x[i]);
        } else {
            // `x := L(j+1:, j+1:) x`, from the last column back
            var k = n;
            while (k > j + 1) {
                k -= 1;
                const t = x[k];
                const col = a + k * lda;
                axpy(T, n - k - 1, t, col + k + 1, x + k + 1);
                if (!unit) x[k] = mul(T, t, col[k]);
            }
            for (j + 1..n) |i| x[i] = mul(T, s, x[i]);
        }
    }
}

/// `y[0..len] += t x[0..len]`: `c` by the selected core's `axpy` kernel, the
/// rest by a loop.
fn axpy(comptime T: type, len: usize, t: T, x: [*]const T, y: [*]T) void {
    if (comptime T == types.Complex32) {
        if (len == 0) return;
        const k = portable.kernel(T, interface.table(T), .axpy_k);
        _ = @call(.auto, k, .{ @as(BlasLong, @intCast(len)), 0, 0 } ++ util.scalarArgs(T, t) ++ .{ util.raw(T, x), 1, util.raw(T, y), 1, util.raw(T, y), 0 });
    } else for (0..len) |i| y[i] = add(T, y[i], mul(T, t, x[i]));
}

/// `1 / v`: complex as `ztrti2_U.c` has it, by the ratio of the smaller part
/// to the larger.
fn recip(comptime T: type, v: T) T {
    if (comptime !isComplex(T)) return 1 / v;
    if (@abs(v.re) >= @abs(v.im)) {
        const ratio = v.im / v.re;
        const den = 1 / (v.re * (1 + ratio * ratio));
        return .init(den, -ratio * den);
    }
    const ratio = v.re / v.im;
    const den = 1 / (v.im * (1 + ratio * ratio));
    return .init(ratio * den, -den);
}

// ---- lauum, lauu2 ----------------------------------------------------------------

/// `?LAUUM`: `U Uᴴ` (`u`) or `Lᴴ L` (`l`) of the triangular `n x n` factor
/// in `A`'s `uplo` triangle, into that triangle. The other triangle is never
/// read. Complex: the diagonal comes out real, as `xLAUUM`'s. The upper is
/// routed to Accelerate (macOS on arm64) where it runs faster (`accel.lauum`).
pub fn lauum(allocator: Allocator, io: Io, comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) LauumError!void {
    comptime ops.requireFloat(T, "lauum");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    if (n == 0) return;
    // its `INFO` is 0: the arguments are checked
    if (accel.lauum(T, uplo, @intCast(n), a.ptr, @intCast(lda)) != null) return;
    return product(allocator, io, T, uplo == .u, n, a.ptr, lda, interface.threads(.lauum, T, n));
}

/// `lauum`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn lauumWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) LauumError!void {
    return lauum(cache.allocator(), io, T, uplo, n, a, lda);
}

/// `?LAUU2`: `lauum` unblocked (`lauu2_U.c` and the rest, as loops).
pub fn lauu2(comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) ArgError!void {
    comptime ops.requireFloat(T, "lauu2");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    if (n == 0) return;
    unblockedProduct(T, uplo == .u, n, a.ptr, lda);
}

/// `lauum`'s algorithm: the single form at every size, its `herk` and `trmm`
/// on up to `want` workers (`interface.threads`), else one. Upstream's
/// `lauum_[UL]_parallel.c`, blocks of half `n`, took 0.72 to 1.45 times
/// this one's time on one thread, 0.96 to 1.88 on 16 (Zen 3, issue #1357).
pub fn product(allocator: Allocator, io: Io, comptime T: type, upper: bool, n: usize, a: [*]T, lda: usize, want: ?u32) driver.Error!void {
    const vt = interface.table(T);
    const blk = driver.Blocking.of(T, vt);
    return productSingle(allocator, io, T, vt, upper, interface.dtbOf(vt), blk.q, n, a, lda, want orelse 1);
}

/// `lauum_U_single.c` and `lauum_L_single.c`: `lauu2` on `vt`'s kernels up
/// to `dtb_entries` (issues #722, #1357; f32 on loops, faster at n 64 and
/// 1024 on Zen 5, issue #1446), else blocks of `Q`, or a
/// quarter of `n` up to `4 * Q`, each first adding
/// its off-diagonal part's product into the part already made, then
/// multiplied by its diagonal block, then that block recursively.
fn productSingle(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, upper: bool, dtb: usize, q: usize, n: usize, a: [*]T, lda: usize, want: u32) driver.Error!void {
    if (n <= dtb) {
        if (comptime T == f32) return unblockedProduct(T, upper, n, a, lda);
        return kernelProduct(allocator, T, vt, upper, n, a, lda);
    }
    const blocking = if (n <= 4 * q) (n + 3) / 4 else q;
    var j: usize = 0;
    while (j < n) : (j += blocking) {
        const bk = @min(n - j, blocking);
        try offDiagonal(allocator, io, T, vt, upper, j, bk, a, lda, want);
        try productSingle(allocator, io, T, vt, upper, dtb, q, bk, a + j * (lda + 1), lda, want);
    }
}

/// Block `j` (`bk` wide) of `lauum`: with `C` its columns above the
/// diagonal (`u`) or rows left of it, `A(:j, :j) += C Cᴴ` (`HERK_UN`; `l`:
/// `Cᴴ C`, `HERK_LC`), then `C := C U(j, j)ᴴ` (`TRMM_RCUN`; `l`:
/// `L(j, j)ᴴ C`, `TRMM_LCLN`). Each takes at most the workers its public
/// entry point would (issue #841).
fn offDiagonal(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, upper: bool, j: usize, bk: usize, a: [*]T, lda: usize, want: u32) driver.Error!void {
    if (j == 0) return;
    const complex = comptime isComplex(T);
    const one = scalar(T, 1);
    const d = a + j * (lda + 1);
    const c = if (upper) a + j * lda else a + j;
    try driver.syrk(allocator, io, T, vt, complex, upper, !upper, j, bk, one, c, lda, null, 0, one, a, lda, @min(want, threaded.syrkWorkers(T, false, j, bk)));
    const w = @min(want, threaded.triWorkers(T, j, bk, bk));
    if (upper) {
        try driver.trmm(allocator, io, T, vt, false, true, true, complex, false, j, bk, one, d, lda, c, lda, w);
    } else {
        try driver.trmm(allocator, io, T, vt, true, false, true, complex, false, bk, j, one, d, lda, c, lda, w);
    }
}

/// `unblockedProduct` on `vt`'s kernels, as upstream's `lauu2` calls them:
/// `SCAL_K`, `DOTU_K` (complex: `DOTC_K`'s real part) and `GEMV_N`, `GEMV_T`
/// (`GEMV_O`, `GEMV_U`), one gemv buffer for all (issue #722).
fn kernelProduct(allocator: Allocator, comptime T: type, vt: *const Vtable, upper: bool, n: usize, a: [*]T, lda: usize) Allocator.Error!void {
    const F = Float(T);
    const complex = comptime isComplex(T);
    const k: level2.Ops(T) = .{ .vt = vt };
    var stack: [util.stack_bytes]u8 align(64) = undefined;
    const sc = try util.Scratch(F, 64, 64).init(allocator, &stack, sym.gemvLen(F, if (complex) 2 else 1, n, n));
    defer sc.deinit(allocator);
    const ld: BlasLong = @intCast(lda);
    const one = scalar(T, 1);
    for (0..n) |i| {
        const d = &a[i * (lda + 1)];
        const v = if (upper) a + i * lda else a + i;
        k.scal(@intCast(i + 1), scalar(T, ops.re(T, d.*)), v, if (upper) 1 else ld);
        if (i + 1 == n) continue;
        const len: BlasLong = @intCast(n - i - 1);
        const rs: BlasLong = if (upper) ld else 1;
        const r = if (upper) a + i + (i + 1) * lda else a + i + 1 + i * lda;
        const sum: F = if (complex)
            types.complexOf(portable.kernel(T, vt, .dotc_k)(len, util.raw(T, r), rs, util.raw(T, r), rs)).re
        else
            portable.kernel(T, vt, .dot_k)(len, r, rs, r, rs);
        d.* = scalar(T, ops.re(T, d.*) + sum);
        const ii: BlasLong = @intCast(i);
        if (upper) {
            k.gemvKAs(comptime portable.gemvOp(if (complex) .o else .n), level2.chunkBetween(ii, len), ii, len, one, a + (i + 1) * lda, ld, r, ld, v, 1, sc.ptr);
        } else {
            k.gemvKAs(comptime portable.gemvOp(if (complex) .u else .t), level2.chunkBetween(len, ii), len, ii, one, a + i + 1, ld, r, 1, v, ld, sc.ptr);
        }
    }
}

/// `lauu2_U.c`, `lauu2_L.c`, `zlauu2_U.c`, `zlauu2_L.c`: for each `i`, column
/// `i` to the diagonal (`l`: row `i`) times the real `A(i, i)` (`SCAL_K`),
/// then, but for the last, `A(i, i)` plus the rest of row (`l`: column)
/// `i`'s squared magnitudes (`DOTU_K`, `DOTC_K`; the diagonal comes out
/// real) and the column (`l`: row) above (left of) it plus the block right
/// of (below) it times that row conjugated (`GEMV_N`, `GEMV_O`; `GEMV_T`,
/// `GEMV_U`).
pub fn unblockedProduct(comptime T: type, upper: bool, n: usize, a: [*]T, lda: usize) void {
    const F = Float(T);
    for (0..n) |i| {
        const d = &a[i * (lda + 1)];
        const aii = ops.re(T, d.*);
        // column `i` (`l`: row `i`) up to and with the diagonal
        const s: usize = if (upper) 1 else lda;
        const v = if (upper) a + i * lda else a + i;
        for (0..i + 1) |k| v[k * s] = ops.mulReal(T, v[k * s], aii);
        if (i + 1 == n) continue;
        // the rest of row `i` (`l`: column `i`)
        const rs: usize = if (upper) lda else 1;
        const r = if (upper) a + i + (i + 1) * lda else a + i + 1 + i * lda;
        const len = n - i - 1;
        var sum: F = 0;
        for (0..len) |k| sum += ops.abs2(T, r[k * rs]);
        d.* = scalar(T, ops.re(T, d.*) + sum);
        if (upper) {
            // `A(:i, i) += A(:i, i+1:) conj(A(i, i+1:))`, a column at a time
            if (comptime T == f32 or T == f64) if (upperByVectors(T, n, i, a, lda)) continue;
            for (0..len) |k| {
                const t = conj(T, r[k * lda]);
                const col = a + (i + 1 + k) * lda;
                for (0..i) |row| v[row] = add(T, v[row], mul(T, t, col[row]));
            }
        } else {
            // `A(i, :i) += A(i+1:, :i)ᵀ conj(A(i+1:, i))`, a dot each
            for (0..i) |c| {
                const col = a + i + 1 + c * lda;
                var t = scalar(T, 0);
                for (0..len) |k| t = add(T, t, mul(T, col[k], conj(T, r[k])));
                v[c * lda] = add(T, v[c * lda], t);
            }
        }
    }
}

/// `unblockedProduct`'s upper update of column `i` with its rows held in
/// vectors over one pass of the columns, each row summed in the loop's
/// order, so the same bits (Zen 5, issue #1446). The last vector's rows past
/// `i` are computed and dropped; false where they would pass `n` or more
/// than 64 rows are left.
fn upperByVectors(comptime T: type, n: usize, i: usize, a: [*]T, lda: usize) bool {
    const L = 8;
    const chunks = std.math.divCeil(usize, i, L) catch unreachable;
    if (chunks == 0 or chunks > 8 or chunks * L > n) return false;
    switch (chunks) {
        inline 1...8 => |c| upperChunks(T, c, L, n, i, a, lda),
        else => unreachable,
    }
    return true;
}

fn upperChunks(comptime T: type, comptime C: usize, comptime L: usize, n: usize, i: usize, a: [*]T, lda: usize) void {
    const V = @Vector(L, T);
    const v = a + i * lda;
    var acc: [C]V = undefined;
    inline for (0..C) |q| acc[q] = v[q * L ..][0..L].*;
    for (i + 1..n) |j| {
        const t: V = @splat(a[i + j * lda]);
        const col = a + j * lda;
        inline for (0..C) |q| acc[q] = acc[q] + t * @as(V, col[q * L ..][0..L].*);
    }
    inline for (0..C - 1) |q| v[q * L ..][0..L].* = acc[q];
    const base = (C - 1) * L;
    const keep = std.simd.iota(usize, L) + @as(@Vector(L, usize), @splat(base)) < @as(@Vector(L, usize), @splat(i));
    v[base..][0..L].* = @select(T, keep, acc[C - 1], @as(V, v[base..][0..L].*));
}

// ---- trtrs -----------------------------------------------------------------------

/// `?TRTRS`: solves `op(A) X = B` for the `n x nrhs` `X`, in place of `B`,
/// `A` triangular (`uplo`, `diag`). `trans` is `n`, `t`, `r` (`conj(A)`) or
/// `c` (`Aᴴ`); real `r` and `c` are `n` and `t`, as upstream takes them,
/// where the reference takes no `r`. One right-hand side is `trsv`, as
/// upstream's `trtrs_single.c` has it.
///
/// For a non-unit `diag`, a zero on the diagonal returns `error.Singular`
/// before `B` is touched, even for `nrhs = 0`, as the reference.
pub fn trtrs(allocator: Allocator, io: Io, comptime T: type, uplo: Uplo, trans: Trans, diag: Diag, n: usize, nrhs: usize, a: []const T, lda: usize, b: []T, ldb: usize) TrtrsError!void {
    comptime ops.requireFloat(T, "trtrs");
    try interface.takes(trans);
    try interface.holdsTriangle(uplo, n, a.len, lda);
    try util.holds(b.len, n, nrhs, ldb);
    if (n == 0) return;
    if (diag == .n and firstZero(T, n, a.ptr, lda) != null) return error.Singular;
    if (nrhs == 0) return;
    const vt = interface.table(T);
    if (nrhs == 1) return triangular.trsvTable(allocator, io, T, vt, uplo, trans, diag, n, a.ptr, lda, b.ptr);
    const want = interface.threads(.trtrs, T, n) orelse 1;
    try driver.trsm(allocator, io, T, vt, true, uplo == .u, trans.transposed(), trans.conjA(), diag == .u, n, nrhs, scalar(T, 1), a.ptr, lda, b.ptr, ldb, want);
}

/// `trtrs`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn trtrsWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, trans: Trans, diag: Diag, n: usize, nrhs: usize, a: []const T, lda: usize, b: []T, ldb: usize) TrtrsError!void {
    return trtrs(cache.allocator(), io, T, uplo, trans, diag, n, nrhs, a, lda, b, ldb);
}

test "unblockedProduct upper: the vector update gives the scalar loop's bits" {
    const bitwise = @import("../blas/_test/bitwise.zig");
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    var prng: std.Random.DefaultPrng = .init(1446);
    const rnd = prng.random();
    inline for (.{ f32, f64 }) |T| for (1..80) |n| for ([_]usize{ n, n + 5 }) |lda| {
        var a: [85 * 80]T = undefined;
        for (a[0 .. lda * n]) |*e| e.* = rnd.float(T) * 2 - 1;
        var want = a;
        // `lauu2_U.c` as scalar loops
        for (0..n) |i| {
            const aii = want[i * (lda + 1)];
            for (0..i + 1) |r| want[r + i * lda] *= aii;
            if (i + 1 == n) continue;
            var sum: T = 0;
            for (i + 1..n) |j| sum += want[i + j * lda] * want[i + j * lda];
            want[i * (lda + 1)] += sum;
            for (i + 1..n) |j| {
                const t = want[i + j * lda];
                for (0..i) |r| want[r + i * lda] += t * want[r + j * lda];
            }
        }
        unblockedProduct(T, true, n, &a, lda);
        try std.testing.expectEqualSlices(T, want[0 .. lda * n], a[0 .. lda * n]);
    };
}
