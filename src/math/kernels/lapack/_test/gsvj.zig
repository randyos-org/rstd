//! Tests: `gsvj0` and `gsvj1` (#1024). `gsvj0`'s sweeps on random and
//! graded `m x n` matrices leave `A diag(d)` with orthogonal columns, `sva`
//! their norms in descending order and equal to `gesvd`'s singular values,
//! and `V diag(d)` orthogonal with `A₀ V = A` (the rotations scale both
//! alike); `gsvj1`'s across two orthogonalized halves keep the last two and
//! the norms.

const std = @import("std");
const types = @import("../../blas/types.zig");
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const sweeps = @import("../gsvj0.zig");
const across = @import("../gsvj1.zig");

const testing = std.testing;
const Mat = ops.Mat;

/// `A`'s kinds: random; random with columns graded by `2^-j`.
const Kind = enum { random, graded };

fn fail(comptime F: type, kind: Kind, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gsvj0 {s} {t} {d}x{d}: {s} {any}\n", .{ @typeName(F), kind, m, n, what, value });
    return error.TestUnexpectedResult;
}

fn case(comptime F: type, kind: Kind, m: usize, n: usize) !void {
    const al = testing.allocator;
    const a0 = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a0);
    check.fill(F, a0.slice(), m * 31 + n);
    if (kind == .graded) for (0..n) |j| for (0..m) |i| {
        a0.at(i, j).* = std.math.ldexp(a0.get(i, j), -@as(i32, @intCast(j)));
    };
    const a = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a);
    a.copyFrom(a0);
    const v = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, v);
    for (0..n) |j| for (0..n) |i| {
        v.at(i, j).* = if (i == j) 1 else 0;
    };
    const fbuf = try al.alloc(F, 3 * n + m);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const sva = fbuf[n..][0..n];
    const want = fbuf[2 * n ..][0..n];
    const work = fbuf[3 * n ..][0..m];
    @memset(d, 1);
    for (0..n) |j| {
        var s: F = 0;
        for (0..m) |i| s += a.get(i, j) * a.get(i, j);
        sva[j] = @sqrt(s);
    }
    const eps = std.math.floatEps(F);
    const sfmin = std.math.floatMin(F);
    // `dgesvj.f`'s `TOL = CTOL eps`, `CTOL = m`; above `eps` for `m = 1`
    const tol = @as(F, @floatFromInt(@max(m, 2))) * eps;
    const done = try sweeps.gsvj0(F, check.io, .compute, m, n, a.slice(), a.ld, d, sva, n, v.slice(), v.ld, eps, sfmin, tol, 30, work);
    if (!done) return fail(F, kind, m, n, "converged", done);
    // `gesvd`'s singular values of `A₀`
    const ac = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, ac);
    ac.copyFrom(a0);
    try svd.gesvd(al, check.io, F, .none, .none, m, n, ac.slice(), ac.ld, want, &.{}, 1, &.{}, 1, null);
    const mx = want[0];
    const nf: F = @floatFromInt(@max(m, n));
    for (sva, want, 0..) |x, y, j| {
        if (j > 0 and sva[j - 1] < x) return fail(F, kind, m, n, "descending", j);
        if (!(@abs(x - y) <= 64 * nf * eps * mx)) return fail(F, kind, m, n, "singular value", .{ j, x, y });
    }
    // `A diag(d)`'s columns orthogonal, `V diag(d)` orthogonal, `A₀ V = A`
    for (0..n) |p| for (0..n) |q| {
        var s: F = 0;
        var t: F = 0;
        for (0..m) |i| s += a.get(i, p) * d[p] * a.get(i, q) * d[q];
        for (0..n) |i| t += v.get(i, p) * d[p] * v.get(i, q) * d[q];
        if (p != q and !(@abs(s) <= 64 * nf * eps * mx * mx)) return fail(F, kind, m, n, "orthogonal columns", .{ p, q, s });
        if (!(@abs(t - @as(F, if (p == q) 1 else 0)) <= 64 * nf * eps)) return fail(F, kind, m, n, "V orthogonal", .{ p, q, t });
    };
    for (0..n) |j| for (0..m) |i| {
        var s: F = 0;
        for (0..n) |k| s += a0.get(i, k) * v.get(k, j);
        if (!(@abs(s - a.get(i, j)) * d[j] <= 64 * nf * eps * mx)) return fail(F, kind, m, n, "A V", .{ i, j });
    };
}

test "gsvj0: Jacobi sweeps orthogonalize A diag(d), gesvd's singular values, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for (std.meta.tags(Kind)) |kind| for ([_][2]usize{ .{ 1, 1 }, .{ 5, 3 }, .{ 12, 12 }, .{ 30, 17 }, .{ 40, 40 } }) |mn| try case(F, kind, mn[0], mn[1]);
    };
}

fn split(comptime F: type, m: usize, n: usize, n1: usize) !void {
    const al = testing.allocator;
    const a0 = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a0);
    check.fill(F, a0.slice(), m * 7 + n1);
    const a = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a);
    a.copyFrom(a0);
    const v = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, v);
    for (0..n) |j| for (0..n) |i| {
        v.at(i, j).* = if (i == j) 1 else 0;
    };
    const fbuf = try al.alloc(F, 2 * n + m);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const sva = fbuf[n..][0..n];
    const work = fbuf[2 * n ..][0..m];
    @memset(d, 1);
    const eps = std.math.floatEps(F);
    const sfmin = std.math.floatMin(F);
    const tol = @as(F, @floatFromInt(@max(m, 2))) * eps;
    // each half orthogonal first, by `gsvj0` on its own columns and `V`'s block
    for ([_][2]usize{ .{ 0, n1 }, .{ n1, n - n1 } }) |h| {
        const j0 = h[0];
        const w = h[1];
        for (j0..j0 + w) |j| {
            var s: F = 0;
            for (0..m) |i| s += a.get(i, j) * a.get(i, j);
            sva[j] = @sqrt(s);
        }
        _ = try sweeps.gsvj0(F, check.io, .apply, m, w, a.slice()[j0 * a.ld ..], a.ld, d[j0..], sva[j0..], n, v.slice()[j0 * v.ld ..], v.ld, eps, sfmin, tol, 30, work);
    }
    // across the halves only, so not always to convergence
    _ = try across.gsvj1(F, check.io, .apply, m, n, n1, a.slice(), a.ld, d, sva, n, v.slice(), v.ld, eps, sfmin, tol, 30, work);
    const nf: F = @floatFromInt(@max(m, n));
    var mx: F = 0;
    for (sva) |x| mx = @max(mx, x);
    for (0..n) |j| {
        if (j > 0 and sva[j - 1] < sva[j]) return fail(F, .random, m, n, "gsvj1 descending", j);
        var s: F = 0;
        for (0..m) |i| s += a.get(i, j) * a.get(i, j);
        if (!(@abs(@sqrt(s) * d[j] - sva[j]) <= 64 * nf * eps * mx)) return fail(F, .random, m, n, "gsvj1 norm", .{ j, @sqrt(s) * d[j], sva[j] });
    }
    for (0..n) |p| for (0..n) |q| {
        var t: F = 0;
        for (0..n) |i| t += v.get(i, p) * d[p] * v.get(i, q) * d[q];
        if (!(@abs(t - @as(F, if (p == q) 1 else 0)) <= 64 * nf * eps)) return fail(F, .random, m, n, "gsvj1 V orthogonal", .{ p, q, t });
    };
    for (0..n) |j| for (0..m) |i| {
        var s: F = 0;
        for (0..n) |k| s += a0.get(i, k) * v.get(k, j);
        if (!(@abs(s - a.get(i, j)) * d[j] <= 64 * nf * eps * mx)) return fail(F, .random, m, n, "gsvj1 A V", .{ i, j });
    };
}

test "gsvj1: sweeps across a split of orthogonal halves keep A V and the norms, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for ([_][3]usize{ .{ 6, 4, 2 }, .{ 20, 12, 5 }, .{ 40, 40, 16 } }) |c| try split(F, c[0], c[1], c[2]);
    };
}
