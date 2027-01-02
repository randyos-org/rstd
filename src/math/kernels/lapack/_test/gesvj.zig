//! Tests: `gesvj` (#1025, #1028), as Reference-LAPACK 3.12.0's
//! `TESTING/EIG/ddrvbd.f` and `zdrvbd.f` check `?GESVJ`: the singular
//! values against `gesvd`'s, `A₀ V = U Σ`, `U` and `V` orthonormal, for
//! general, upper and lower triangular `A` (past 64 columns, the triangular
//! blocks' first sweeps), graded and rank-deficient matrices, every job,
//! real and complex; bad arguments.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const jacobi = @import("../gesvj.zig");

const testing = std.testing;
const Mat = ops.Mat;
const Float = types.Float;
const MatrixShape = jacobi.MatrixShape;

/// `A`'s kinds: random; columns graded by `2^-j`; rank deficient (every
/// third column a copy of the one before).
const Kind = enum { random, graded, deficient };

fn fail(comptime T: type, kind: Kind, shape: MatrixShape, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gesvj {s} {t} {t} {d}x{d}: {s} {any}\n", .{ @typeName(T), kind, shape, m, n, what, value });
    return error.TestUnexpectedResult;
}

fn matrix(comptime T: type, kind: Kind, shape: MatrixShape, a: Mat(T)) void {
    check.fill(T, a.slice(), a.rows * 13 + a.cols);
    for (0..a.cols) |j| for (0..a.rows) |i| {
        const x = a.at(i, j);
        if ((shape == .upper and i > j) or (shape == .lower and i < j)) x.* = ops.zero(T);
        if (kind == .graded) x.* = ops.mulReal(T, x.*, std.math.ldexp(@as(Float(T), 1), -@as(i32, @intCast(j))));
    };
    if (kind == .deficient and shape == .general) for (0..a.cols) |j| {
        if (j % 3 == 2) for (0..a.rows) |i| {
            a.at(i, j).* = a.get(i, j - 1);
        };
    };
}

/// `x(:, p)ᴴ x(:, q)` over `rows`.
fn gram(comptime T: type, x: Mat(T), rows: usize, p: usize, q: usize) T {
    var s = ops.zero(T);
    for (0..rows) |i| s = ops.add(T, s, ops.mul(T, ops.conj(T, x.get(i, p)), x.get(i, q)));
    return s;
}

fn case(comptime T: type, kind: Kind, shape: MatrixShape, m: usize, n: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const a0 = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a0);
    matrix(T, kind, shape, a0);
    const a = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a);
    const v = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, v);
    const fbuf = try al.alloc(F, 2 * n);
    defer al.free(fbuf);
    const sva = fbuf[0..n];
    const want = fbuf[n..][0..n];
    const ac = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, ac);
    ac.copyFrom(a0);
    try svd.gesvd(al, check.io, T, .none, .none, m, n, ac.slice(), ac.ld, want, &.{}, 1, &.{}, 1, null);
    const eps = std.math.floatEps(F);
    const nf: F = @floatFromInt(@max(m, n));
    const tol = 64 * nf * eps;
    const mx = want[0];
    for ([_]jacobi.LeftJob(F){ .none, .compute }) |jobu| for ([_]jacobi.RotationJob{ .none, .compute }) |jobv| {
        a.copyFrom(a0);
        const r = try jacobi.gesvj(al, check.io, T, shape, jobu, jobv, m, n, a.slice(), a.ld, sva, 0, v.slice(), v.ld);
        if (!r.converged) return fail(T, kind, shape, m, n, "converged", r);
        for (sva, want, 0..) |x, y, j| if (!(@abs(r.scale * x - y) <= tol * mx)) return fail(T, kind, shape, m, n, "singular value", .{ j, r.scale * x, y });
        if (jobu == .none or jobv == .none) continue;
        // `U`'s columns are only orthonormal for values well above rounding
        var good: usize = 0;
        for (sva) |x| good += @intFromBool(r.scale * x > @sqrt(eps) * mx);
        // `A₀ V = U Σ` over `U`'s normalized columns (the real reference
        // counts none for `n = 1`, though it scales it), then `Uᴴ U`, `Vᴴ V`
        const ucols = if (n == 1) r.rank else @min(r.safe, good);
        for (0..ucols) |j| for (0..m) |i| {
            var s = ops.zero(T);
            for (0..n) |k| s = ops.add(T, s, ops.mul(T, a0.get(i, k), v.get(k, j)));
            const us = ops.mulReal(T, a.get(i, j), r.scale * sva[j]);
            if (!(ops.abs(T, ops.sub(T, s, us)) <= tol * mx)) return fail(T, kind, shape, m, n, "A V = U Σ", .{ i, j });
        };
        for (0..n) |p| for (0..n) |q| {
            const id = if (p == q) ops.one(T) else ops.zero(T);
            if (!(ops.abs(T, ops.sub(T, gram(T, v, n, p, q), id)) <= tol)) return fail(T, kind, shape, m, n, "V orthonormal", .{ p, q });
            if (p >= good or q >= good) continue;
            if (!(ops.abs(T, ops.sub(T, gram(T, a, m, p, q), id)) <= tol)) return fail(T, kind, shape, m, n, "U orthonormal", .{ p, q });
        };
    };
}

test "gesvj: ddrvbd's checks, general and triangular, graded and deficient, every type" {
    inline for (lcheck.test_types) |T| {
        for ([_][2]usize{ .{ 1, 1 }, .{ 7, 3 }, .{ 20, 20 }, .{ 50, 31 } }) |mn| for (std.meta.tags(Kind)) |kind| try case(T, kind, .general, mn[0], mn[1]);
        // triangular, past 64 columns
        for ([_]MatrixShape{ .upper, .lower }) |shape| for ([_]Kind{ .random, .graded }) |kind| try case(T, kind, shape, 80, 80);
    }
}

test "gesvj: zero matrix, bad arguments" {
    const al = testing.allocator;
    var a: [6]f64 = @splat(0);
    var sva: [2]f64 = undefined;
    var v: [4]f64 = undefined;
    const z = try jacobi.gesvj(al, check.io, f64, .general, .compute, .compute, 3, 2, &a, 3, &sva, 0, &v, 2);
    try testing.expectEqual(@as(usize, 0), z.rank);
    try testing.expectEqual(@as(f64, 1), a[0]);
    const e = testing.expectError;
    try e(error.TooManyColumns, jacobi.gesvj(al, check.io, f64, .general, .none, .none, 2, 3, &a, 2, &sva, 0, &v, 2));
    try e(error.ToleranceTooSmall, jacobi.gesvj(al, check.io, f64, .general, .{ .compute_tol = 1 }, .none, 3, 2, &a, 3, &sva, 0, &v, 2));
    try e(error.LeadingDimensionTooSmall, jacobi.gesvj(al, check.io, f64, .general, .none, .none, 3, 2, &a, 2, &sva, 0, &v, 2));
    try e(error.SliceTooShort, jacobi.gesvj(al, check.io, f64, .general, .none, .none, 3, 2, &a, 3, sva[0..1], 0, &v, 2));
}
