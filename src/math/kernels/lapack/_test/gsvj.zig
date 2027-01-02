//! Tests: `gsvj0` and `gsvj1` (#1024, #1027), real and complex. `gsvj0`'s
//! sweeps on random and graded `m x n` matrices leave `A diag(d)` (complex:
//! `A`) with orthogonal columns, `sva` their norms in descending order and
//! equal to `gesvd`'s singular values, and `V diag(d)` (complex: `V`)
//! unitary with `A₀ V = A` (the rotations scale both alike); `gsvj1`'s
//! across two orthogonalized halves keep the last two and the norms.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const sweeps = @import("../gsvj0.zig");
const across = @import("../gsvj1.zig");

const testing = std.testing;
const Mat = ops.Mat;
const Float = types.Float;
const isComplex = types.isComplex;

/// `A`'s kinds: random; random with columns graded by `2^-j`.
const Kind = enum { random, graded };

fn fail(comptime T: type, kind: Kind, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gsvj {s} {t} {d}x{d}: {s} {any}\n", .{ @typeName(T), kind, m, n, what, value });
    return error.TestUnexpectedResult;
}

/// Column `j`'s factor in the invariants: `d(j)` for a real `T`, else 1.
fn scaleOf(comptime T: type, d: []const T, j: usize) Float(T) {
    return if (comptime isComplex(T)) 1 else d[j];
}

/// `x(:, p)ᴴ x(:, q)` over `rows`, each column times its factor.
fn gram(comptime T: type, x: Mat(T), rows: usize, d: []const T, p: usize, q: usize) T {
    var s = ops.zero(T);
    for (0..rows) |i| s = ops.add(T, s, ops.mul(T, ops.conj(T, x.get(i, p)), x.get(i, q)));
    return ops.mulReal(T, s, scaleOf(T, d, p) * scaleOf(T, d, q));
}

fn identity(comptime T: type, v: Mat(T)) void {
    for (0..v.cols) |j| for (0..v.rows) |i| {
        v.at(i, j).* = if (i == j) ops.one(T) else ops.zero(T);
    };
}

fn norms(comptime T: type, a: Mat(T), sva: []Float(T), from: usize, to: usize) void {
    for (from..to) |j| {
        var s: Float(T) = 0;
        for (0..a.rows) |i| s += ops.abs2(T, a.get(i, j));
        sva[j] = @sqrt(s);
    }
}

/// `V diag(d)` unitary and `A₀ V = A` within `tol`.
fn invariants(comptime T: type, kind: Kind, a0: Mat(T), a: Mat(T), v: Mat(T), d: []const T, tol: Float(T), mx: Float(T)) !void {
    const m = a.rows;
    const n = a.cols;
    for (0..n) |p| for (0..n) |q| {
        const t = ops.sub(T, gram(T, v, n, d, p, q), if (p == q) ops.one(T) else ops.zero(T));
        if (!(ops.abs(T, t) <= tol)) return fail(T, kind, m, n, "V unitary", .{ p, q });
    };
    for (0..n) |j| for (0..m) |i| {
        var s = ops.zero(T);
        for (0..n) |k| s = ops.add(T, s, ops.mul(T, a0.get(i, k), v.get(k, j)));
        if (!(ops.abs(T, ops.sub(T, s, a.get(i, j))) * scaleOf(T, d, j) <= tol * mx)) return fail(T, kind, m, n, "A V", .{ i, j });
    };
}

fn case(comptime T: type, kind: Kind, m: usize, n: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const a0 = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a0);
    check.fill(T, a0.slice(), m * 31 + n);
    if (kind == .graded) for (0..n) |j| for (0..m) |i| {
        a0.at(i, j).* = ops.mulReal(T, a0.get(i, j), std.math.ldexp(@as(F, 1), -@as(i32, @intCast(j))));
    };
    const a = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a);
    a.copyFrom(a0);
    const v = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, v);
    identity(T, v);
    const d = try al.alloc(T, n);
    defer al.free(d);
    @memset(d, ops.one(T));
    const work = try al.alloc(T, m);
    defer al.free(work);
    const fbuf = try al.alloc(F, 2 * n);
    defer al.free(fbuf);
    const sva = fbuf[0..n];
    const want = fbuf[n..][0..n];
    norms(T, a, sva, 0, n);
    const eps = std.math.floatEps(F);
    const sfmin = std.math.floatMin(F);
    // `dgesvj.f`'s `TOL = CTOL eps`, `CTOL = m`; above `eps` for `m = 1`
    const tol = @as(F, @floatFromInt(@max(m, 2))) * eps;
    const done = try sweeps.gsvj0(T, check.io, .compute, m, n, a.slice(), a.ld, d, sva, n, v.slice(), v.ld, eps, sfmin, tol, 30, work);
    if (!done) return fail(T, kind, m, n, "converged", done);
    // `gesvd`'s singular values of `A₀`
    const ac = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, ac);
    ac.copyFrom(a0);
    try svd.gesvd(al, check.io, T, .none, .none, m, n, ac.slice(), ac.ld, want, &.{}, 1, &.{}, 1, null);
    const mx = want[0];
    const nf: F = @floatFromInt(@max(m, n));
    const bound = 64 * nf * eps;
    for (sva, want, 0..) |x, y, j| {
        if (j > 0 and sva[j - 1] < x) return fail(T, kind, m, n, "descending", j);
        if (!(@abs(x - y) <= bound * mx)) return fail(T, kind, m, n, "singular value", .{ j, x, y });
    }
    for (0..n) |p| for (0..n) |q| {
        if (p != q and !(ops.abs(T, gram(T, a, m, d, p, q)) <= bound * mx * mx)) return fail(T, kind, m, n, "orthogonal columns", .{ p, q });
    };
    try invariants(T, kind, a0, a, v, d, bound, mx);
}

test "gsvj0: Jacobi sweeps orthogonalize A, gesvd's singular values, every type" {
    inline for (lcheck.test_types) |T| {
        for (std.meta.tags(Kind)) |kind| for ([_][2]usize{ .{ 1, 1 }, .{ 5, 3 }, .{ 12, 12 }, .{ 30, 17 }, .{ 40, 40 } }) |mn| try case(T, kind, mn[0], mn[1]);
    }
}

fn split(comptime T: type, m: usize, n: usize, n1: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const a0 = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a0);
    check.fill(T, a0.slice(), m * 7 + n1);
    const a = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a);
    a.copyFrom(a0);
    const v = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, v);
    identity(T, v);
    const d = try al.alloc(T, n);
    defer al.free(d);
    @memset(d, ops.one(T));
    const work = try al.alloc(T, m);
    defer al.free(work);
    const sva = try al.alloc(F, n);
    defer al.free(sva);
    const eps = std.math.floatEps(F);
    const sfmin = std.math.floatMin(F);
    const tol = @as(F, @floatFromInt(@max(m, 2))) * eps;
    // each half orthogonal first, by `gsvj0` on its own columns and `V`'s block
    for ([_][2]usize{ .{ 0, n1 }, .{ n1, n - n1 } }) |h| {
        const j0 = h[0];
        const w = h[1];
        norms(T, a, sva, j0, j0 + w);
        _ = try sweeps.gsvj0(T, check.io, .apply, m, w, a.slice()[j0 * a.ld ..], a.ld, d[j0..], sva[j0..], n, v.slice()[j0 * v.ld ..], v.ld, eps, sfmin, tol, 30, work);
    }
    // across the halves only, so not always to convergence
    _ = try across.gsvj1(T, check.io, .apply, m, n, n1, a.slice(), a.ld, d, sva, n, v.slice(), v.ld, eps, sfmin, tol, 30, work);
    const nf: F = @floatFromInt(@max(m, n));
    var mx: F = 0;
    for (sva) |x| mx = @max(mx, x);
    for (0..n) |j| {
        if (j > 0 and sva[j - 1] < sva[j]) return fail(T, .random, m, n, "gsvj1 descending", j);
        var s: F = 0;
        for (0..m) |i| s += ops.abs2(T, a.get(i, j));
        if (!(@abs(@sqrt(s) * scaleOf(T, d, j) - sva[j]) <= 64 * nf * eps * mx)) return fail(T, .random, m, n, "gsvj1 norm", j);
    }
    try invariants(T, .random, a0, a, v, d, 64 * nf * eps, mx);
}

test "gsvj1: sweeps across a split of orthogonal halves keep A V and the norms, every type" {
    inline for (lcheck.test_types) |T| {
        for ([_][3]usize{ .{ 6, 4, 2 }, .{ 20, 12, 5 }, .{ 40, 40, 16 } }) |c| try split(T, c[0], c[1], c[2]);
    }
}
