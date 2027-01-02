//! The level-3 routines' `*With` forms: each is its plain routine (`api.zig`)
//! with its scratch from a caller-owned `ScratchCache`, for repeated calls
//! on an allocator that would hand back fresh pages each time (issue #1481).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const api = @import("api.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Io = std.Io;
const Float = types.Float;
const Trans = types.Trans;
const Uplo = types.Uplo;
const Diag = types.Diag;
const Side = types.Side;
const Error = api.Error;
const BatchError = api.BatchError;
const HalfPrecision = api.HalfPrecision;
const GemmGroup = api.GemmGroup;

/// `gemm`, its scratch from `cache`.
pub fn gemmWith(cache: *ScratchCache, io: Io, comptime T: type, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.gemm(cache.allocator(), io, T, transa, transb, m, n, k, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `gemm3m`, its scratch from `cache`.
pub fn gemm3mWith(cache: *ScratchCache, io: Io, comptime T: type, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.gemm3m(cache.allocator(), io, T, transa, transb, m, n, k, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `gemmt`, its scratch from `cache`.
pub fn gemmtWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, transa: Trans, transb: Trans, m: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.gemmt(cache.allocator(), io, T, uplo, transa, transb, m, k, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `gemmHalf`, its scratch from `cache`.
pub fn gemmHalfWith(cache: *ScratchCache, io: Io, comptime kind: HalfPrecision, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: kind.Out(), a: []const kind.In(), lda: usize, b: []const kind.In(), ldb: usize, beta: kind.Out(), c: []kind.Out(), ldc: usize) Error!void {
    return api.gemmHalf(cache.allocator(), io, kind, transa, transb, m, n, k, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `symm`, its scratch from `cache`.
pub fn symmWith(cache: *ScratchCache, io: Io, comptime T: type, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.symm(cache.allocator(), io, T, side, uplo, m, n, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `hemm`, its scratch from `cache`.
pub fn hemmWith(cache: *ScratchCache, io: Io, comptime T: type, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.hemm(cache.allocator(), io, T, side, uplo, m, n, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `symm3m`, its scratch from `cache`.
pub fn symm3mWith(cache: *ScratchCache, io: Io, comptime T: type, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.symm3m(cache.allocator(), io, T, side, uplo, m, n, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `hemm3m`, its scratch from `cache`.
pub fn hemm3mWith(cache: *ScratchCache, io: Io, comptime T: type, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.hemm3m(cache.allocator(), io, T, side, uplo, m, n, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `syrk`, its scratch from `cache`.
pub fn syrkWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: T, a: []const T, lda: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.syrk(cache.allocator(), io, T, uplo, trans, n, k, alpha, a, lda, beta, c, ldc);
}

/// `herk`, its scratch from `cache`.
pub fn herkWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: Float(T), a: []const T, lda: usize, beta: Float(T), c: []T, ldc: usize) Error!void {
    return api.herk(cache.allocator(), io, T, uplo, trans, n, k, alpha, a, lda, beta, c, ldc);
}

/// `syr2k`, its scratch from `cache`.
pub fn syr2kWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void {
    return api.syr2k(cache.allocator(), io, T, uplo, trans, n, k, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `her2k`, its scratch from `cache`.
pub fn her2kWith(cache: *ScratchCache, io: Io, comptime T: type, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: Float(T), c: []T, ldc: usize) Error!void {
    return api.her2k(cache.allocator(), io, T, uplo, trans, n, k, alpha, a, lda, b, ldb, beta, c, ldc);
}

/// `trmm`, its scratch from `cache`.
pub fn trmmWith(cache: *ScratchCache, io: Io, comptime T: type, side: Side, uplo: Uplo, transa: Trans, diag: Diag, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []T, ldb: usize) Error!void {
    return api.trmm(cache.allocator(), io, T, side, uplo, transa, diag, m, n, alpha, a, lda, b, ldb);
}

/// `trsm`, its scratch from `cache`.
pub fn trsmWith(cache: *ScratchCache, io: Io, comptime T: type, side: Side, uplo: Uplo, transa: Trans, diag: Diag, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []T, ldb: usize) Error!void {
    return api.trsm(cache.allocator(), io, T, side, uplo, transa, diag, m, n, alpha, a, lda, b, ldb);
}

/// `gemmBatch`, its scratch from `cache`.
pub fn gemmBatchWith(cache: *ScratchCache, io: Io, comptime T: type, groups: []const GemmGroup(T, T)) BatchError!void {
    return api.gemmBatch(cache.allocator(), io, T, groups);
}

/// `gemmHalfBatch`, its scratch from `cache`.
pub fn gemmHalfBatchWith(cache: *ScratchCache, io: Io, comptime kind: HalfPrecision, groups: []const GemmGroup(kind.In(), kind.Out())) BatchError!void {
    return api.gemmHalfBatch(cache.allocator(), io, kind, groups);
}

/// `gemmBatchStrided`, its scratch from `cache`.
pub fn gemmBatchStridedWith(cache: *ScratchCache, io: Io, comptime T: type, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: T, a: []const T, lda: usize, stride_a: usize, b: []const T, ldb: usize, stride_b: usize, beta: T, c: []T, ldc: usize, stride_c: usize, count: usize) Error!void {
    return api.gemmBatchStrided(cache.allocator(), io, T, transa, transb, m, n, k, alpha, a, lda, stride_a, b, ldb, stride_b, beta, c, ldc, stride_c, count);
}

/// `gemmHalfBatchStrided`, its scratch from `cache`.
pub fn gemmHalfBatchStridedWith(cache: *ScratchCache, io: Io, comptime kind: HalfPrecision, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: kind.Out(), a: []const kind.In(), lda: usize, stride_a: usize, b: []const kind.In(), ldb: usize, stride_b: usize, beta: kind.Out(), c: []kind.Out(), ldc: usize, stride_c: usize, count: usize) Error!void {
    return api.gemmHalfBatchStrided(cache.allocator(), io, kind, transa, transb, m, n, k, alpha, a, lda, stride_a, b, ldb, stride_b, beta, c, ldc, stride_c, count);
}
