//! `?GGES`: the generalized Schur form from `ggev_complex.zig`'s `reduce`
//! and the QZ, as faer v0.24.4's `compute_gevd_generic` builds it before
//! its eigenvectors (`faer/src/linalg/gevd/mod.rs`, MIT); `gges` orders it
//! by a selection over `tgsen`, as `dgges.f` and `zgges.f`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const ops = @import("ops.zig");
const ggev_complex = @import("ggev_complex.zig");
const qz_complex = @import("qz_complex.zig");
const qz_complex_blocked = @import("qz_complex_blocked.zig");
const qz_real_blocked = @import("qz_real_blocked.zig");
const schur = @import("schur.zig");
const tgsen_reorder = @import("tgsen.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Eigenvalues = schur.Eigenvalues;
const ReorderVectors = schur.ReorderVectors;

pub const VectorJob = ggev_complex.VectorJob;
pub const GgevError = ggev_complex.GgevError;

/// `?GGES`, complex: `(A, B) = (Q S Zᴴ, Q T Zᴴ)` with `S` and `T` upper
/// triangular (in `a` and `b`; `T`'s diagonal real and nonnegative), the
/// eigenvalues `alpha[j] / beta[j]` their diagonals, and the Schur vectors
/// `Q` in `vsl` and `Z` in `vsr` as `jobvsl` and `jobvsr` ask.
pub fn ggesComplex(allocator: Allocator, io: Io, comptime T: type, jobvsl: VectorJob, jobvsr: VectorJob, n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: []T, beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgevError!void {
    comptime ops.requireComplex(T, "ggesComplex");
    if (alpha.len < n or beta.len < n) return error.SliceTooShort;
    const left = jobvsl == .compute;
    const right = jobvsr == .compute;
    try check(T, n, a, lda, b, ldb, left, vsl, ldvsl, right, vsr, ldvsr);
    if (n == 0) return;
    try ggev_complex.reduce(allocator, io, T, left, right, n, a, lda, b, ldb, vsl, ldvsl, vsr, ldvsr);
    qz_complex_blocked.hgeqzRouted(allocator, io, T, .schur_form, if (left) .accumulate else .none, if (right) .accumulate else .none, n, 0, n, a, lda, b, ldb, alpha, beta, vsl, ldvsl, vsr, ldvsr) catch |e| return ops.narrow(GgevError, e);
}

/// `ggesComplex`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn ggesComplexWith(cache: *ScratchCache, io: Io, comptime T: type, jobvsl: VectorJob, jobvsr: VectorJob, n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: []T, beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgevError!void {
    return ggesComplex(cache.allocator(), io, T, jobvsl, jobvsr, n, a, lda, b, ldb, alpha, beta, vsl, ldvsl, vsr, ldvsr);
}

/// `?GGES`, real: as `ggesComplex` with the real generalized Schur form, `S`
/// quasi-triangular (a 2 x 2 block per complex pair, `T`'s block diagonal)
/// and the eigenvalues `(alphar[j] + i alphai[j]) / beta[j]`.
pub fn ggesReal(allocator: Allocator, io: Io, comptime T: type, jobvsl: VectorJob, jobvsr: VectorJob, n: usize, a: []T, lda: usize, b: []T, ldb: usize, alphar: []T, alphai: []T, beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgevError!void {
    comptime ops.requireReal(T, "ggesReal");
    if (alphar.len < n or alphai.len < n or beta.len < n) return error.SliceTooShort;
    const left = jobvsl == .compute;
    const right = jobvsr == .compute;
    try check(T, n, a, lda, b, ldb, left, vsl, ldvsl, right, vsr, ldvsr);
    if (n == 0) return;
    try ggev_complex.reduce(allocator, io, T, left, right, n, a, lda, b, ldb, vsl, ldvsl, vsr, ldvsr);
    qz_real_blocked.hgeqzRouted(allocator, io, T, .schur_form, if (left) .accumulate else .none, if (right) .accumulate else .none, n, 0, n, a, lda, b, ldb, alphar, alphai, beta, vsl, ldvsl, vsr, ldvsr) catch |e| return ops.narrow(GgevError, e);
}

/// `ggesReal`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn ggesRealWith(cache: *ScratchCache, io: Io, comptime T: type, jobvsl: VectorJob, jobvsr: VectorJob, n: usize, a: []T, lda: usize, b: []T, ldb: usize, alphar: []T, alphai: []T, beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgevError!void {
    return ggesReal(cache.allocator(), io, T, jobvsl, jobvsr, n, a, lda, b, ldb, alphar, alphai, beta, vsl, ldvsl, vsr, ldvsr);
}

fn check(comptime T: type, n: usize, a: []T, lda: usize, b: []T, ldb: usize, left: bool, vsl: []T, ldvsl: usize, right: bool, vsr: []T, ldvsr: usize) GgevError!void {
    try util.holds(a.len, n, n, lda);
    try util.holds(b.len, n, n, ldb);
    if (left) try util.holds(vsl.len, n, n, ldvsl);
    if (right) try util.holds(vsr.len, n, n, ldvsr);
}

/// `gges`'s sort: which eigenvalues `alpha / beta` go first; real
/// `(alphar, alphai, beta)`, complex `(alpha, beta)`.
pub fn PairSelector(comptime T: type) type {
    return if (isComplex(T)) *const fn (T, T) bool else *const fn (Float(T), Float(T), Float(T)) bool;
}

/// What `gges` returns: `ggesComplex`'s and `ggesReal`'s, `SelectChanged`
/// for the reference's `INFO = n + 2` (rounding in the reordering changed
/// which eigenvalues `select` picks), `SwapRejected` for its `n + 3` (a swap
/// too ill-conditioned to make).
pub const GgesError = GgevError || error{ SelectChanged, SwapRejected };

/// `?GGES` (`dgges.f`, `zgges.f`, Reference-LAPACK 3.12.0, OpenBLAS
/// v0.3.34-317) with its `SORT`: `ggesComplex` or `ggesReal`, then with
/// `select` `tgsen` moves the eigenvalues it picks to the top-left of `(S,
/// T)`, updating `Q` and `Z` as asked. Returns the reference's `sdim`: the
/// count `select` picks after the reordering (a real pair counts 2, and
/// moves if either is picked), 0 without `select`.
pub fn gges(allocator: Allocator, io: Io, comptime T: type, jobvsl: VectorJob, jobvsr: VectorJob, select: ?PairSelector(T), n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: Eigenvalues(T), beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgesError!usize {
    comptime ops.requireFloat(T, "gges");
    try schur.eigenvaluesHold(T, alpha, n);
    if (comptime isComplex(T)) {
        try ggesComplex(allocator, io, T, jobvsl, jobvsr, n, a, lda, b, ldb, alpha, beta, vsl, ldvsl, vsr, ldvsr);
    } else try ggesReal(allocator, io, T, jobvsl, jobvsr, n, a, lda, b, ldb, alpha.re, alpha.im, beta, vsl, ldvsl, vsr, ldvsr);
    const pick = select orelse return 0;
    if (n == 0) return 0;
    const bwork = try allocator.alloc(bool, n);
    defer allocator.free(bwork);
    for (bwork, 0..) |*s, i| s.* = picked(T, pick, alpha, beta, i);
    const vl: ReorderVectors = if (jobvsl == .compute) .update else .none;
    const vr: ReorderVectors = if (jobvsr == .compute) .update else .none;
    _ = tgsen_reorder.tgsen(allocator, io, T, .none, vl, vr, bwork, n, a, lda, b, ldb, alpha, beta, vsl, ldvsl, vsr, ldvsr) catch |e| switch (e) {
        error.SwapRejected, error.OutOfMemory, error.Canceled => |x| return x,
        // checked by `ggesComplex` and `ggesReal`
        else => unreachable,
    };
    return recount(T, pick, n, alpha, beta);
}

/// `gges`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn ggesWith(cache: *ScratchCache, io: Io, comptime T: type, jobvsl: VectorJob, jobvsr: VectorJob, select: ?PairSelector(T), n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: Eigenvalues(T), beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgesError!usize {
    return gges(cache.allocator(), io, T, jobvsl, jobvsr, select, n, a, lda, b, ldb, alpha, beta, vsl, ldvsl, vsr, ldvsr);
}

/// Whether `select` picks eigenvalue `i`.
fn picked(comptime T: type, pick: PairSelector(T), alpha: Eigenvalues(T), beta: []const T, i: usize) bool {
    return if (comptime isComplex(T)) pick(alpha[i], beta[i]) else pick(alpha.re[i], alpha.im[i], beta[i]);
}

/// `dgges.f`'s and `zgges.f`'s check of the reordering: `sdim` counted
/// again, `SelectChanged` when a picked eigenvalue follows one not picked
/// (real: a pair picked if either is).
fn recount(comptime T: type, pick: PairSelector(T), n: usize, alpha: Eigenvalues(T), beta: []const T) error{SelectChanged}!usize {
    var sdim: usize = 0;
    var changed = false;
    var lastsl = true;
    if (comptime isComplex(T)) {
        for (0..n) |i| {
            const cursl = picked(T, pick, alpha, beta, i);
            if (cursl) sdim += 1;
            if (cursl and !lastsl) changed = true;
            lastsl = cursl;
        }
    } else {
        var lst2sl = true;
        // 0, else 1 on a pair's first and -1 on its second, as `IP`
        var ip: i2 = 0;
        for (0..n) |i| {
            var cursl = picked(T, pick, alpha, beta, i);
            if (alpha.im[i] == 0) {
                if (cursl) sdim += 1;
                ip = 0;
                if (cursl and !lastsl) changed = true;
            } else if (ip == 1) {
                cursl = cursl or lastsl;
                lastsl = cursl;
                if (cursl) sdim += 2;
                ip = -1;
                if (cursl and !lst2sl) changed = true;
            } else ip = 1;
            lst2sl = lastsl;
            lastsl = cursl;
        }
    }
    return if (changed) error.SelectChanged else sdim;
}

// ---- tests ---------------------------------------------------------------------

const testing = std.testing;
const blas_check = @import("../blas/_test/check.zig");
const pencil = @import("_test/pencil.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

fn ggesCase(comptime T: type, n: usize, seed: u64) !void {
    const al = testing.allocator;
    const complex = comptime types.isComplex(T);
    const F = types.Float(T);
    const a0 = try al.alloc(T, n * n);
    defer al.free(a0);
    const b0 = try al.alloc(T, n * n);
    defer al.free(b0);
    blas_check.fill(T, a0, seed);
    blas_check.fill(T, b0, seed + 1);
    const a = try al.dupe(T, a0);
    defer al.free(a);
    const b = try al.dupe(T, b0);
    defer al.free(b);
    const q = try al.alloc(T, n * n);
    defer al.free(q);
    const z = try al.alloc(T, n * n);
    defer al.free(z);
    const w = try al.alloc(T, 3 * n);
    defer al.free(w);
    const ld = @max(n, 1);
    if (complex) {
        try ggesComplex(al, blas_check.io, T, .compute, .compute, n, a, ld, b, ld, w[0..n], w[n .. 2 * n], q, ld, z, ld);
    } else try ggesReal(al, blas_check.io, T, .compute, .compute, n, a, ld, b, ld, w[0..n], w[n .. 2 * n], w[2 * n ..], q, ld, z, ld);
    const tol = 60 * @as(F, @floatFromInt(n * n)) * std.math.floatEps(F);
    for (0..n) |j| for (j + 1..n) |i| {
        try testing.expect(ops.isZero(T, b[i + j * n]));
        // `S` triangular, or below a real pair's 2 x 2 block
        const pair_row = !complex and i == j + 1 and w[n + j] != 0;
        if (!pair_row) try testing.expect(ops.isZero(T, a[i + j * n]));
    };
    try testing.expect(pencil.unitary(T, n, q) <= tol);
    try testing.expect(pencil.unitary(T, n, z) <= tol);
    try testing.expect(pencil.residual(T, n, q, a, z, a0) <= tol * 4);
    try testing.expect(pencil.residual(T, n, q, b, z, b0) <= tol * 4);
}

test "ggesComplex, ggesReal: (A, B) = (Q S Zᴴ, Q T Zᴴ), the forms as promised" {
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| for ([_]usize{ 0, 1, 2, 5, 13 }) |n| try ggesCase(T, n, n * 9 + 2);
}
