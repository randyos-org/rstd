//! Cholesky factor, solve and inverse: OpenBLAS v0.3.34-317's `potrf`,
//! `potf2` and `potri` (`interface/lapack/potrf.c`, `potf2.c`, `potri.c` and
//! their `z` forms, `lapack/potrf/`, `lapack/potf2/`) with Reference-LAPACK's
//! `xPOTRF2` semantics (`lapack-netlib/SRC/zpotrf2.f`), and `xPOTRS`
//! (`zpotrs.f`). Departures and threading: design.md's LAPACK section.

const std = @import("std");
const types = @import("../blas/types.zig");
const util = @import("../blas/util.zig");
const driver = @import("../blas/blas3/driver.zig");
const blas_tri = @import("../blas/blas3/triangular.zig");
const accel = @import("../blas/apple_accel.zig");
const Vtable = @import("../blas/Vtable.zig");
const ops = @import("ops.zig");
const threading = @import("../blas/threading.zig");
const interface = @import("interface.zig");
const Kept = @import("Kept.zig");
const tri = @import("triangular.zig");
const level2 = @import("../blas/blas2/ops.zig");
const sym = @import("../blas/blas2/symmetric.zig");
const portable = @import("../blas/portable.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Uplo = types.Uplo;
const Float = types.Float;
const isComplex = types.isComplex;
const BlasLong = types.BlasLong;
const scalar = ops.scalar;
const re = ops.re;
const abs2 = ops.abs2;
const add = ops.add;
const sub = ops.sub;
const mulConj = ops.mulConj;
const divReal = ops.divReal;

/// What `potrs` returns: a reversed `uplo`, a slice too short or a leading
/// dimension too small, and the allocator's and cancellation.
pub const PotrsError = interface.TriangleError || Allocator.Error || Io.Cancelable;

/// What `potrfChecked` returns.
pub const CheckedError = interface.TriangleError || Allocator.Error || Io.Cancelable;

/// What `potrf` returns: `NotPositiveDefinite` when a leading minor is not
/// positive definite, and `CheckedError`'s.
pub const PotrfError = CheckedError || error{NotPositiveDefinite};

/// What `potf2` returns, which allocates nothing.
pub const Potf2Error = interface.TriangleError || error{NotPositiveDefinite};

/// What `potri` returns: `Singular` when the factor has a zero on its
/// diagonal.
pub const PotriError = interface.TriangleError || Allocator.Error || Io.Cancelable || error{Singular};

// ---- potrf, potf2 ---------------------------------------------------------------

/// `?POTRF`: the Cholesky factor of the Hermitian (real: symmetric)
/// positive-definite `n x n` `A`, from and into its `uplo` triangle:
/// `A = Uᴴ U` for `u`, `A = L Lᴴ` for `l`. The other triangle and the
/// imaginary parts of the diagonal are never read; the factor's diagonal
/// comes out real and positive.
///
/// When a leading minor is not positive definite (a pivot not positive, or
/// NaN), returns `error.NotPositiveDefinite`, `A` partly factored: the
/// factor's columns (`u`: rows) before that pivot, the failed pivot on the
/// diagonal, partial updates elsewhere. The order of that minor is not
/// reported (issue #314); `potrfChecked` returns it.
///
/// Routed to Accelerate (macOS), a failure leaves its partial factor in `A`.
pub fn potrf(allocator: Allocator, io: Io, comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) PotrfError!void {
    if (try potrfChecked(allocator, io, T, uplo, n, a, lda) != null) return error.NotPositiveDefinite;
}

/// `accel.potrf`, or null where rstd runs it. A real upper one keeps the
/// strictly lower triangle across the call: Accelerate uses it as scratch on
/// Apple Silicon (issue #537).
fn potrfAccel(allocator: Allocator, comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) Allocator.Error!?isize {
    const scratched = comptime accel.potrf_scratches_lower and !isComplex(T);
    if (!scratched or uplo != .u or n < 2 or !accel.routing()) return accel.potrf(T, uplo, @intCast(n), a.ptr, @intCast(lda));
    const kept = try allocator.alloc(T, n * (n - 1) / 2);
    defer allocator.free(kept);
    var at: usize = 0;
    for (0..n - 1) |j| {
        const len = n - 1 - j;
        @memcpy(kept[at..][0..len], a[j * lda + j + 1 ..][0..len]);
        at += len;
    }
    const info = accel.potrf(T, uplo, @intCast(n), a.ptr, @intCast(lda));
    at = 0;
    for (0..n - 1) |j| {
        const len = n - 1 - j;
        @memcpy(a[j * lda + j + 1 ..][0..len], kept[at..][0..len]);
        at += len;
    }
    return info;
}

/// `potrf`, a failure returned as the index (0-based) of the first pivot
/// that is not positive, or null: the leading minor one larger is not
/// positive definite, `A` partly factored as `potrf` leaves it. Not in
/// `rstd.math.kernels.lapack`: MATLAB's `[R, p] = chol(A)` `p`, for a caller wanting it.
pub fn potrfChecked(allocator: Allocator, io: Io, comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) CheckedError!?usize {
    comptime ops.requireFloat(T, "potrf");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    if (n == 0) return null;
    // Accelerate's `INFO`, 1-based at its ABI
    if (try potrfAccel(allocator, T, uplo, n, a, lda)) |info| return if (info == 0) null else @intCast(info - 1);
    const vt = interface.table(T);
    const blk = driver.Blocking.of(T, vt);
    const upper = uplo == .u;
    const w = interface.threads(.potrf, T, n) orelse return factor(allocator, T, vt, upper, interface.dtbOf(vt), blk.q, n, a.ptr, lda);
    // one packing space for every team, as upstream's one buffer per call
    var kept: Kept = .init(allocator);
    defer kept.deinit();
    return factorParallel(kept.allocator(), io, T, vt, upper, blk, n, a.ptr, lda, w, threading.team_grain, interface.block_grain);
}

/// `?POTF2`: `potrf` unblocked (`potf2_U.c` and the rest, as loops), with
/// its errors.
pub fn potf2(comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) Potf2Error!void {
    comptime ops.requireFloat(T, "potf2");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    if (n == 0) return;
    if (unblocked(T, uplo == .u, n, a.ptr, lda) != null) return error.NotPositiveDefinite;
}

/// `potrf_U_single.c` and `potrf_L_single.c`: the index of the first pivot
/// that is not positive, or null. Each fuses the panel's `trsm` with the
/// update's `herk` as upstream does (`trailingFused`, `trailingFusedLower`).
fn factor(allocator: Allocator, comptime T: type, vt: *const Vtable, upper: bool, dtb: usize, q: usize, n: usize, a: [*]T, lda: usize) Allocator.Error!?usize {
    const W = driver.Work(T);
    // the gemv buffer for blocks up to `dtb / 2`, in whole `T`s
    const g = W.up((gemvLen(T, @min(n, dtb / 2)) + cs(T) - 1) / cs(T));
    var stack: [driver.stack_bytes]u8 align(W.alignment) = undefined;
    if (n <= dtb / 2) {
        const sc = try util.Scratch(T, W.alignment, W.alignment).init(allocator, &stack, g);
        defer sc.deinit(allocator);
        return kernelUnblocked(T, vt, upper, n, a, lda, util.raw(T, sc.ptr));
    }
    const blk = driver.Blocking.of(T, vt);
    const l = Packing(T).lens(blk, n);
    const sc = try util.Scratch(T, W.alignment, W.alignment).init(allocator, &stack, g + W.up(l[0]) + W.total(l[1..4].*));
    defer sc.deinit(allocator);
    const pk: Packing(T) = .{ .gemv = util.raw(T, sc.ptr), .tri = sc.ptr + g, .w = W.at(sc.ptr + g + W.up(l[0]), l[1..4].*) };
    return factorOn(T, vt, blk, upper, dtb, q, n, a, lda, pk);
}

/// `factor`'s loop on `pk`.
fn factorOn(comptime T: type, vt: *const Vtable, blk: driver.Blocking, upper: bool, dtb: usize, q: usize, n: usize, a: [*]T, lda: usize, pk: Packing(T)) ?usize {
    if (n <= dtb / 2) return kernelUnblocked(T, vt, upper, n, a, lda, pk.gemv);
    // `(n + 3) / 4` and `n / 4` as upstream has them
    const blocking = if (n > 4 * q) q else if (upper) (n + 3) / 4 else @max(1, n / 4);
    var j: usize = 0;
    while (j < n) : (j += blocking) {
        const bk = @min(n - j, blocking);
        const d = a + j * (lda + 1);
        if (factorOn(T, vt, blk, upper, dtb, q, bk, d, lda, pk)) |k| return k + j;
        const rest = n - j - bk;
        if (rest == 0) continue;
        if (upper) trailingFused(T, vt, blk, rest, bk, d, lda, pk) else trailingFusedLower(T, vt, blk, rest, bk, d, lda, pk);
    }
    return null;
}

/// `factor`'s packing space on one worker: `gemv` the base case's gemv
/// buffer, `tri` the factored block's triangle, `w` `herk`'s rows, `A12`'s
/// columns (`R` of them) and a tile.
fn Packing(comptime T: type) type {
    return struct {
        gemv: [*]Float(T),
        tri: [*]T,
        w: driver.Work(T),

        fn lens(blk: driver.Blocking, n: usize) [4]usize {
            const depth = @min(n, blk.q);
            return .{ depth * depth, @min(n, @max(blk.p, rowStep(blk))) * depth, depth * @min(n, blk.r), blk.um * blk.un };
        }
    };
}

/// `potrf_U_single.c`'s update after the `bk` just factored at `d`, `rest`
/// columns past it: each chunk of `A12`'s columns packed once and solved
/// there by `U11⁻ᴴ` (`TRSM_KERNEL_LT`, `_LC` complex), the packing then
/// `herk`'s `B` (`HERK_UC`) for `A22 -= A12ᴴ A12`, column block by block.
fn trailingFused(comptime T: type, vt: *const Vtable, blk: driver.Blocking, rest: usize, bk: usize, d: [*]T, lda: usize, pk: Packing(T)) void {
    const complex = comptime isComplex(T);
    const o: driver.Tri = .{ .left = true, .upper = true, .trans = true, .conj = complex, .unit = false };
    const du = blas_tri.unitTag(T, false);
    const desc: driver.Desc = .{ .rows = .t, .cols = .n, .conj = if (complex) .l else .n, .region = .upper, .real_diag = complex };
    const a12 = d + bk * lda;
    const a22 = a12 + bk;
    const x: driver.Matrix(T) = .{ .p = a12, .ld = lda };
    blas_tri.triPack(T, vt, .trsm, .i, .{ .upper = true, .across = false }, false, bk, bk, d, lda, 0, 0, 0, pk.tri);
    var js: usize = 0;
    while (js < rest) : (js += blk.r) {
        const min_j = @min(rest - js, blk.r);
        var jjs = js;
        while (jjs < js + min_j) {
            const min_jj = blk.chunk(js + min_j - jjs);
            const pb = pk.w.sb + bk * (jjs - js);
            driver.colsCopy(T, vt, false, bk, min_jj, a12 + jjs * lda, lda, pb);
            var is: usize = 0;
            while (is < bk) : (is += blk.p) {
                const min_i = @min(bk - is, blk.p);
                blas_tri.triRun(T, vt, .trsm, o, false, min_i, min_jj, bk, du, pk.tri + bk * is, pb, a12 + is + jjs * lda, lda, @intCast(is));
            }
            jjs += min_jj;
        }
        // the rows of `A22` the column block meets, as `syrk`'s loops take them
        const r_hi = js + min_j;
        var is: usize = 0;
        while (is < r_hi) {
            const min_i = driver.Blocking.split(r_hi - is, blk.p, blk.um);
            driver.packRows(T, vt, desc, x, bk, min_i, 0, is, pk.w.sa);
            herkBlock(T, vt, desc, blk, is, min_i, js, min_j, bk, pk, a22, lda);
            is += min_i;
        }
    }
}

/// `potrf_L_single.c`'s update after the `bk` just factored at `d`, `rest`
/// rows below it: each row block of `A21` packed once, solved there by
/// `L11⁻ᴴ` (`TRSM_KERNEL_RT`, `_RC` complex) and taken at once by `herk`
/// (`HERK_LN`) for `A22 -= A21 A21ᴴ` in the first `R` columns, whose `B`
/// it also packs from the solved rows; then the later column blocks.
fn trailingFusedLower(comptime T: type, vt: *const Vtable, blk: driver.Blocking, rest: usize, bk: usize, d: [*]T, lda: usize, pk: Packing(T)) void {
    const complex = comptime isComplex(T);
    const o: driver.Tri = .{ .left = false, .upper = false, .trans = true, .conj = complex, .unit = false };
    const du = blas_tri.unitTag(T, false);
    const desc: driver.Desc = .{ .rows = .n, .cols = .t, .conj = if (complex) .r else .n, .region = .lower, .real_diag = complex };
    const a21 = d + bk;
    const a22 = a21 + bk * lda;
    // whole panels of both unrolls, so `B`'s columns pack block by block
    const rows = rowStep(blk);
    blas_tri.triPack(T, vt, .trsm, .o, .{ .upper = false, .across = true }, false, bk, bk, d, lda, 0, 0, 0, pk.tri);
    const min_j = @min(rest, blk.r);
    var is: usize = 0;
    while (is < rest) : (is += rows) {
        const min_i = @min(rest - is, rows);
        driver.rowsCopy(T, vt, false, bk, min_i, a21 + is, lda, pk.w.sa);
        blas_tri.triRun(T, vt, .trsm, o, true, min_i, bk, bk, du, pk.w.sa, pk.tri, a21 + is, lda, 0);
        if (is < min_j) driver.colsCopy(T, vt, true, bk, @min(min_i, min_j - is), a21 + is, lda, pk.w.sb + bk * is);
        // the columns not yet packed lie above these rows, outside the triangle
        herkBlock(T, vt, desc, blk, is, min_i, 0, min_j, bk, pk, a22, lda);
    }
    var js = min_j;
    while (js < rest) : (js += blk.r) {
        const nj = @min(rest - js, blk.r);
        driver.colsCopy(T, vt, true, bk, nj, a21 + js, lda, pk.w.sb);
        is = js;
        while (is < rest) {
            const min_i = driver.Blocking.split(rest - is, blk.p, blk.um);
            driver.rowsCopy(T, vt, false, bk, min_i, a21 + is, lda, pk.w.sa);
            herkBlock(T, vt, desc, blk, is, min_i, js, nj, bk, pk, a22, lda);
            is += min_i;
        }
    }
}

/// `trailingFusedLower`'s row block: `P` rounded down to whole panels of
/// `unroll_m` and `unroll_n`, at least one of each.
fn rowStep(blk: driver.Blocking) usize {
    const step = std.math.lcm(blk.um, blk.un);
    return @max(step, blk.p / step * step);
}

/// `A22 -= A21ᴴ A21` (`A21 A21ᴴ` lower) on rows `[is, is + mi)` and columns
/// `[js, js + nj)`, from `pk`'s packed rows and columns, chunk by chunk as
/// `syrk`'s loops call `driver.block`.
fn herkBlock(comptime T: type, vt: *const Vtable, desc: driver.Desc, blk: driver.Blocking, is: usize, mi: usize, js: usize, nj: usize, bk: usize, pk: Packing(T), c: [*]T, ldc: usize) void {
    var jjs = js;
    while (jjs < js + nj) {
        const min_jj = blk.chunk(js + nj - jjs);
        driver.block(T, vt, desc, blk, is, mi, jjs, min_jj, bk, scalar(T, -1), null, pk.w.sa, pk.w.sb + bk * (jjs - js), c, ldc, pk.w.tmp);
        jjs += min_jj;
    }
}

/// `potrf_U_parallel.c` and `potrf_L_parallel.c`: blocks of half the order
/// rounded up to `unroll_n`, at most `Q`, each factored recursively, until
/// `4 * unroll_n` is left for `factor`; the drivers take up to `want`
/// workers, one per `grain` of each call (`threading.crew`). Upstream drops
/// to `factor` for one thread; here a block does whose first updates would
/// each take one worker at `block`, by its size alone (`threads`,
/// `oneWorker`): `factor` is the faster at one worker to n = 128 (issue #546).
pub fn factorParallel(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, upper: bool, blk: driver.Blocking, n: usize, a: [*]T, lda: usize, want: u32, grain: u64, block: u64) driver.Error!?usize {
    const blocking = @min((n / 2 + blk.un - 1) / blk.un * blk.un, blk.q);
    if (n <= 4 * blk.un or oneWorker(T, block, n, blocking)) return factor(allocator, T, vt, upper, interface.dtbOf(vt), blk.q, n, a, lda);
    var i: usize = 0;
    while (i < n) : (i += blocking) {
        const bk = @min(n - i, blocking);
        const d = a + i * (lda + 1);
        if (try factorParallel(allocator, io, T, vt, upper, blk, bk, d, lda, want, grain, block)) |k| return k + i;
        try trailing(allocator, io, T, vt, upper, n - i - bk, bk, d, lda, want, grain);
    }
    return null;
}

/// Whether the `trsm` and `herk` after the first `bk` of an order `n` block
/// each take one worker at `grain`, whatever the workers.
fn oneWorker(comptime T: type, grain: u64, n: usize, bk: usize) bool {
    const any = std.math.maxInt(u32);
    const rest = n - @min(n, bk);
    return threading.crew(T, any, grain, threading.product(&.{ bk, bk, rest })) == 1 and threading.crew(T, any, grain, threading.product(&.{ rest, rest, bk })) == 1;
}

/// The `rest` columns (`u`: rows) past the `bk` just factored at `d`:
/// `A12 := U11^-H A12; A22 -= A12^H A12`, or `A21 := A21 L11^-H;
/// A22 -= A21 A21^H` (`TRSM_LCUN`, `HERK_UC`; `TRSM_RCLN`, `HERK_LN`).
/// Each takes `want` workers, at most one per `grain` (`threading.crew`).
fn trailing(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, upper: bool, rest: usize, bk: usize, d: [*]T, lda: usize, want: u32, grain: u64) driver.Error!void {
    if (rest == 0) return;
    const complex = comptime isComplex(T);
    const one = scalar(T, 1);
    const minus = scalar(T, -1);
    const p = if (upper) d + bk * lda else d + bk;
    const c = d + bk * (lda + 1);
    const solvers = threading.crew(T, want, grain, threading.product(&.{ bk, bk, rest }));
    if (upper) {
        try driver.trsm(allocator, io, T, vt, true, true, true, complex, false, bk, rest, one, d, lda, p, lda, solvers);
    } else {
        try driver.trsm(allocator, io, T, vt, false, false, true, complex, false, rest, bk, one, d, lda, p, lda, solvers);
    }
    try driver.syrk(allocator, io, T, vt, complex, upper, upper, rest, bk, minus, p, lda, null, 0, one, c, lda, threading.crew(T, want, grain, threading.product(&.{ rest, rest, bk })));
}

/// `?POTRS`: solves `A X = B` for the `n x nrhs` `X`, in place of `B`,
/// given `potrf`'s factor of `A` in its `uplo` triangle: `Uᴴ U X = B` or
/// `L Lᴴ X = B`, as two `trsm`s. The other triangle is never read.
pub fn potrs(allocator: Allocator, io: Io, comptime T: type, uplo: Uplo, n: usize, nrhs: usize, a: []const T, lda: usize, b: []T, ldb: usize) PotrsError!void {
    comptime ops.requireFloat(T, "potrs");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    try util.holds(b.len, n, nrhs, ldb);
    if (n == 0 or nrhs == 0) return;
    const vt = interface.table(T);
    const complex = comptime isComplex(T);
    const one = scalar(T, 1);
    const upper = uplo == .u;
    // `u`: `Uᴴ Y = B`, then `U X = Y`; `l`: `L Y = B`, then `Lᴴ X = Y`
    try driver.trsm(allocator, io, T, vt, true, upper, upper, upper and complex, false, n, nrhs, one, a.ptr, lda, b.ptr, ldb, 1);
    try driver.trsm(allocator, io, T, vt, true, upper, !upper, !upper and complex, false, n, nrhs, one, a.ptr, lda, b.ptr, ldb, 1);
}

/// `unblocked` on `vt`'s kernels, as `potf2_U.c`, `potf2_L.c` and their `z`
/// forms call them: `DOTU_K` (`DOTC_K`'s real part), `GEMV_T` (`GEMV_U`) or
/// `GEMV_N` (`GEMV_O`), then `SCAL_K` by `1 / ajj` (issue #1358); `buf` is
/// the gemv buffer (upstream's `sb`).
fn kernelUnblocked(comptime T: type, vt: *const Vtable, upper: bool, n: usize, a: [*]T, lda: usize, buf: [*]Float(T)) ?usize {
    const F = Float(T);
    const complex = comptime isComplex(T);
    const k: level2.Ops(T) = .{ .vt = vt };
    const ld: BlasLong = @intCast(lda);
    const minus = scalar(T, -1);
    for (0..n) |j| {
        const djj = &a[j * (lda + 1)];
        // `upper`: column `j` above the diagonal; else row `j` left of it
        const v = if (upper) a + j * lda else a + j;
        const s: BlasLong = if (upper) 1 else ld;
        const len: BlasLong = @intCast(j);
        const sum: F = if (complex)
            types.complexOf(portable.kernel(T, vt, .dotc_k)(len, util.raw(T, v), s, util.raw(T, v), s)).re
        else
            portable.kernel(T, vt, .dot_k)(len, v, s, v, s);
        const ajj = re(T, djj.*) - sum;
        // `!(ajj > 0)`: NaN fails too, as `xPOTRF2`'s `DISNAN`
        if (!(ajj > 0)) {
            djj.* = scalar(T, ajj);
            return j;
        }
        const d = @sqrt(ajj);
        djj.* = scalar(T, d);
        if (j + 1 == n) continue;
        const rest: BlasLong = @intCast(n - j - 1);
        if (upper) {
            // row `j` right of the diagonal less `U(:j, j)ᴴ U(:j, k)`
            const r = a + j + (j + 1) * lda;
            k.gemvK(comptime portable.gemvOp(if (complex) .u else .t), len, rest, minus, a + (j + 1) * lda, ld, v, 1, r, ld, buf);
            k.scal(rest, scalar(T, 1 / d), r, ld);
        } else {
            // column `j` below the diagonal less `L(k, :j) L(j, :j)ᴴ`
            const c = a + j + 1 + j * lda;
            k.gemvK(comptime portable.gemvOp(if (complex) .o else .n), rest, len, minus, a + j + 1, ld, v, ld, c, 1, buf);
            k.scal(rest, scalar(T, 1 / d), c, 1);
        }
    }
    return null;
}

/// Elements of `F` that `kernelUnblocked`'s gemv takes at order `n`.
fn gemvLen(comptime T: type, n: usize) usize {
    return sym.gemvLen(Float(T), cs(T), n, n);
}

/// Floats per element: 2 complex, else 1.
fn cs(comptime T: type) usize {
    return if (comptime isComplex(T)) 2 else 1;
}

/// `potf2_U.c`, `potf2_L.c` and their `z` forms: the unblocked factor, with
/// upstream's `dot`, `gemv` and `scal` as loops. A pivot that is not
/// positive is stored, and its index (0-based) returned; else null.
pub fn unblocked(comptime T: type, upper: bool, n: usize, a: [*]T, lda: usize) ?usize {
    const F = Float(T);
    for (0..n) |j| {
        const djj = &a[j * (lda + 1)];
        // `upper`: column `j` above the diagonal; else row `j` left of it
        const s: usize = if (upper) 1 else lda;
        const v = if (upper) a + j * lda else a + j;
        var sum: F = 0;
        for (0..j) |i| sum += abs2(T, v[i * s]);
        const ajj = re(T, djj.*) - sum;
        // `!(ajj > 0)`: NaN fails too, as `xPOTRF2`'s `DISNAN`
        if (!(ajj > 0)) {
            djj.* = scalar(T, ajj);
            return j;
        }
        const d = @sqrt(ajj);
        djj.* = scalar(T, d);
        if (upper) {
            // row `j` right of the diagonal: `(A(j, k) - U(:j, j)^H U(:j, k)) / d`
            for (j + 1..n) |k| {
                const c = a + k * lda;
                var t: T = scalar(T, 0);
                for (0..j) |i| t = add(T, t, mulConj(T, v[i], c[i]));
                c[j] = divReal(T, sub(T, c[j], t), d);
            }
        } else {
            // column `j` below the diagonal: `(A(k, j) - L(k, :j) L(j, :j)^H) / d`
            const c = a + j * lda;
            for (0..j) |i| {
                const l = a + i * lda;
                const x = v[i * lda];
                for (j + 1..n) |k| c[k] = sub(T, c[k], mulConj(T, x, l[k]));
            }
            for (j + 1..n) |k| c[k] = divReal(T, c[k], d);
        }
    }
    return null;
}

// ---- potri ---------------------------------------------------------------------

/// `?POTRI`: `A^-1` of the Hermitian (real: symmetric) positive-definite
/// `A` from `potrf`'s factor in its `uplo` triangle, into that triangle:
/// `U^-1 U^-H` or `L^-H L^-1`, as `trtri` (non-unit) then `lauum`. The other
/// triangle is never read.
///
/// A zero on the factor's diagonal returns `error.Singular` before `A` is
/// touched, as the reference's `xTRTRI` fails; upstream's `potri.c` calls `trtri`'s algorithm without that
/// check and divides by the zero.
pub fn potri(allocator: Allocator, io: Io, comptime T: type, uplo: Uplo, n: usize, a: []T, lda: usize) PotriError!void {
    comptime ops.requireFloat(T, "potri");
    try interface.holdsTriangle(uplo, n, a.len, lda);
    if (n == 0) return;
    if (tri.firstZero(T, n, a.ptr, lda) != null) return error.Singular;
    // its `INFO` is 0: the arguments and the diagonal are checked
    if (accel.potri(T, uplo, @intCast(n), a.ptr, @intCast(lda)) != null) return;
    // upstream runs both parallel algorithms, or both single ones
    const w = interface.threads(.potri, T, n);
    try tri.inverse(allocator, io, T, uplo == .u, false, n, a.ptr, lda, w);
    try tri.product(allocator, io, T, uplo == .u, n, a.ptr, lda, w);
}
