//! Tests: `gesvj` (#1025), as Reference-LAPACK 3.12.0's
//! `TESTING/EIG/ddrvbd.f` checks `DGESVJ`: the singular values against
//! `gesvd`'s, `A₀ V = U Σ`, `U` and `V` orthonormal, for general, upper and
//! lower triangular `A` (past 64 columns, the triangular blocks' first
//! sweeps), graded and rank-deficient matrices, every job; bad arguments.

const std = @import("std");
const types = @import("../../blas/types.zig");
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const jacobi = @import("../gesvj.zig");

const testing = std.testing;
const Mat = ops.Mat;
const MatrixShape = jacobi.MatrixShape;

/// `A`'s kinds: random; columns graded by `2^-j`; rank deficient (every
/// third column a copy of the one before).
const Kind = enum { random, graded, deficient };

fn fail(comptime F: type, kind: Kind, shape: MatrixShape, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gesvj {s} {t} {t} {d}x{d}: {s} {any}\n", .{ @typeName(F), kind, shape, m, n, what, value });
    return error.TestUnexpectedResult;
}

fn matrix(comptime F: type, kind: Kind, shape: MatrixShape, a: Mat(F)) void {
    check.fill(F, a.slice(), a.rows * 13 + a.cols);
    for (0..a.cols) |j| for (0..a.rows) |i| {
        const x = a.at(i, j);
        if ((shape == .upper and i > j) or (shape == .lower and i < j)) x.* = 0;
        if (kind == .graded) x.* = std.math.ldexp(x.*, -@as(i32, @intCast(j)));
    };
    if (kind == .deficient and shape == .general) for (0..a.cols) |j| {
        if (j % 3 == 2) for (0..a.rows) |i| {
            a.at(i, j).* = a.get(i, j - 1);
        };
    };
}

fn case(comptime F: type, kind: Kind, shape: MatrixShape, m: usize, n: usize) !void {
    const al = testing.allocator;
    const a0 = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a0);
    matrix(F, kind, shape, a0);
    const a = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a);
    const v = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, v);
    const fbuf = try al.alloc(F, 2 * n);
    defer al.free(fbuf);
    const sva = fbuf[0..n];
    const want = fbuf[n..][0..n];
    const ac = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, ac);
    ac.copyFrom(a0);
    try svd.gesvd(al, check.io, F, .none, .none, m, n, ac.slice(), ac.ld, want, &.{}, 1, &.{}, 1, null);
    const eps = std.math.floatEps(F);
    const nf: F = @floatFromInt(@max(m, n));
    const tol = 64 * nf * eps;
    const mx = want[0];
    for ([_]jacobi.LeftJob(F){ .none, .compute }) |jobu| for ([_]jacobi.RotationJob{ .none, .compute }) |jobv| {
        a.copyFrom(a0);
        const r = try jacobi.gesvj(al, check.io, F, shape, jobu, jobv, m, n, a.slice(), a.ld, sva, 0, v.slice(), v.ld);
        if (!r.converged) return fail(F, kind, shape, m, n, "converged", r);
        for (sva, want, 0..) |x, y, j| if (!(@abs(r.scale * x - y) <= tol * mx)) return fail(F, kind, shape, m, n, "singular value", .{ j, r.scale * x, y });
        if (jobu == .none or jobv == .none) continue;
        // `U`'s columns are only orthonormal for values well above rounding
        var good: usize = 0;
        for (sva) |x| good += @intFromBool(r.scale * x > @sqrt(eps) * mx);
        // `A₀ V = U Σ` over `U`'s normalized columns (the reference counts
        // none for `n = 1`, though it scales it), then `Uᵀ U` and `Vᵀ V`
        const ucols = if (n == 1) r.rank else r.safe;
        for (0..n) |j| for (0..m) |i| {
            var s: F = 0;
            for (0..n) |k| s += a0.get(i, k) * v.get(k, j);
            const us = if (j < ucols) a.get(i, j) * r.scale * sva[j] else 0;
            if (!(@abs(s - us) <= tol * mx)) return fail(F, kind, shape, m, n, "A V = U Σ", .{ i, j, s, us });
        };
        for (0..n) |p| for (0..n) |q| {
            var t: F = 0;
            for (0..n) |i| t += v.get(i, p) * v.get(i, q);
            if (!(@abs(t - @as(F, if (p == q) 1 else 0)) <= tol)) return fail(F, kind, shape, m, n, "V orthonormal", .{ p, q, t });
            if (p >= good or q >= good) continue;
            var u: F = 0;
            for (0..m) |i| u += a.get(i, p) * a.get(i, q);
            if (!(@abs(u - @as(F, if (p == q) 1 else 0)) <= tol)) return fail(F, kind, shape, m, n, "U orthonormal", .{ p, q, u });
        };
    };
}

test "gesvj: ddrvbd's checks, general and triangular, graded and deficient, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for ([_][2]usize{ .{ 1, 1 }, .{ 7, 3 }, .{ 20, 20 }, .{ 50, 31 } }) |mn| for (std.meta.tags(Kind)) |kind| try case(F, kind, .general, mn[0], mn[1]);
        // triangular, past 64 columns
        for ([_]MatrixShape{ .upper, .lower }) |shape| for ([_]Kind{ .random, .graded }) |kind| try case(F, kind, shape, 80, 80);
    };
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
