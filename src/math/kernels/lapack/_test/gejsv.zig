//! Tests: `gejsv` (#1026, #1029), as Reference-LAPACK 3.12.0's
//! `TESTING/EIG/ddrvbd.f` and `zdrvbd.f` check `?GEJSV`: the singular
//! values against `gesvd`'s, `A₀ V = U Σ`, `U` and `V` orthonormal, every
//! `JOBA`, `JOBU` and `JOBV` (`.accumulate` with `U`, and complex without),
//! with and without `JOBR`, `JOBT` and `JOBP`, random, graded,
//! rank-deficient, row-graded, orthogonal-column and mixed matrices, real
//! and complex; bad arguments.

const std = @import("std");
const types = @import("../../blas/types.zig");
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const precond = @import("../gejsv.zig");

const testing = std.testing;
const Mat = ops.Mat;
const Float = types.Float;
const isComplex = types.isComplex;

/// `A`'s kinds: random; columns graded by `2^-2j`; rank deficient (every
/// third column a copy of the one before); rows graded by `2^-3i` and
/// columns by `2^-j`; orthogonal columns of graded norms (`R` almost
/// diagonal, the reference's `ALMORT`); `B diag(2^-2j) C` for random `B`,
/// `C`, ill conditioned past any diagonal scaling.
const Kind = enum { random, graded, deficient, rows, orthogonal, mixed };

fn fail(comptime T: type, kind: Kind, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gejsv {s} {t} {d}x{d}: {s} {any}\n", .{ @typeName(T), kind, m, n, what, value });
    return error.TestUnexpectedResult;
}

fn pow2(comptime T: type, x: T, e: usize) T {
    return ops.mulReal(T, x, std.math.ldexp(@as(Float(T), 1), -@as(i32, @intCast(e))));
}

fn matrix(comptime T: type, kind: Kind, a: Mat(T)) !void {
    check.fill(T, a.slice(), a.rows * 17 + a.cols);
    if (kind == .mixed) {
        const al = testing.allocator;
        const n = a.cols;
        const b = try ops.alloc(T, al, a.rows, n);
        defer ops.free(T, al, b);
        const c = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, c);
        check.fill(T, b.slice(), n * 5 + 1);
        check.fill(T, c.slice(), n * 3 + 2);
        for (0..n) |j| for (0..n) |i| {
            c.at(i, j).* = pow2(T, c.get(i, j), 2 * i);
        };
        lcheck.mul(T, false, b, false, c, a);
        return;
    }
    switch (kind) {
        .random, .mixed => {},
        .graded => for (0..a.cols) |j| for (0..a.rows) |i| {
            a.at(i, j).* = pow2(T, a.get(i, j), 2 * j);
        },
        .deficient => for (0..a.cols) |j| {
            if (j % 3 == 2) for (0..a.rows) |i| {
                a.at(i, j).* = a.get(i, j - 1);
            };
        },
        .rows => for (0..a.cols) |j| for (0..a.rows) |i| {
            a.at(i, j).* = pow2(T, a.get(i, j), 3 * i + j);
        },
        .orthogonal => for (0..a.cols) |j| for (0..a.rows) |i| {
            a.at(i, j).* = if (i == (j * 7 + 3) % a.rows) pow2(T, ops.scalar(T, 1 + @as(Float(T), @floatFromInt(j))), j) else ops.zero(T);
        },
    }
}

/// `x(:, p)ᴴ x(:, q)` over `rows`.
fn gram(comptime T: type, x: Mat(T), rows: usize, p: usize, q: usize) T {
    var s = ops.zero(T);
    for (0..rows) |i| s = ops.add(T, s, ops.mul(T, ops.conj(T, x.get(i, p)), x.get(i, q)));
    return s;
}

const Run = struct { joba: precond.Accuracy, jobu: precond.LeftVectors, jobv: precond.RightVectors, options: precond.Options };

fn case(comptime T: type, kind: Kind, m: usize, n: usize, run: Run) !void {
    const F = Float(T);
    const al = testing.allocator;
    const a0 = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a0);
    try matrix(T, kind, a0);
    const a = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a);
    a.copyFrom(a0);
    const u = try ops.alloc(T, al, m, m);
    defer ops.free(T, al, u);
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
    const r = try precond.gejsv(al, check.io, T, run.joba, run.jobu, run.jobv, run.options, m, n, a.slice(), a.ld, sva, u.slice(), u.ld, v.slice(), v.ld);
    const eps = std.math.floatEps(F);
    const nf: F = @floatFromInt(@max(m, n));
    const tol = 64 * nf * eps;
    const mx = want[0];
    const s = r.scale_num / r.scale_den;
    // the kept values; the cut ones are below `rank`'s threshold
    for (0..r.rank) |j| if (!(@abs(s * sva[j] - want[j]) <= tol * mx)) return fail(T, kind, m, n, "singular value", .{ run, j, s * sva[j], want[j] });
    const lsvec = run.jobu == .thin or run.jobu == .full;
    const rsvec = run.jobv == .compute or run.jobv == .accumulate;
    var good: usize = 0;
    for (sva[0..r.rank]) |x| good += @intFromBool(s * x > @sqrt(eps) * mx);
    for (0..good) |p| for (0..good) |q| {
        const id = if (p == q) ops.one(T) else ops.zero(T);
        if (lsvec and !(ops.abs(T, ops.sub(T, gram(T, u, m, p, q), id)) <= tol)) return fail(T, kind, m, n, "U orthonormal", .{ run, p, q });
        if (rsvec and !(ops.abs(T, ops.sub(T, gram(T, v, n, p, q), id)) <= tol)) return fail(T, kind, m, n, "V orthonormal", .{ run, p, q });
    };
    if (lsvec and rsvec) for (0..good) |j| for (0..m) |i| {
        var t = ops.zero(T);
        for (0..n) |k| t = ops.add(T, t, ops.mul(T, a0.get(i, k), v.get(k, j)));
        if (!(ops.abs(T, ops.sub(T, t, ops.mulReal(T, u.get(i, j), s * sva[j]))) <= tol * mx)) return fail(T, kind, m, n, "A V = U Σ", .{ run, i, j });
    };
}

test "gejsv: ddrvbd's checks, every job, six kinds of matrix, every type" {
    const runs = [_]Run{
        .{ .joba = .c, .jobu = .none, .jobv = .none, .options = .{} },
        .{ .joba = .e, .jobu = .thin, .jobv = .compute, .options = .{} },
        .{ .joba = .f, .jobu = .thin, .jobv = .none, .options = .{} },
        .{ .joba = .g, .jobu = .none, .jobv = .compute, .options = .{} },
        .{ .joba = .a, .jobu = .thin, .jobv = .compute, .options = .{ .kill = true } },
        .{ .joba = .r, .jobu = .thin, .jobv = .accumulate, .options = .{} },
        .{ .joba = .c, .jobu = .full, .jobv = .compute, .options = .{ .perturb = true } },
        .{ .joba = .c, .jobu = .thin, .jobv = .compute, .options = .{ .transpose = true } },
        .{ .joba = .e, .jobu = .thin, .jobv = .compute, .options = .{ .perturb = true, .kill = true } },
    };
    inline for (lcheck.test_types) |T| {
        for (runs) |run| for (std.meta.tags(Kind)) |kind| for ([_][2]usize{ .{ 1, 1 }, .{ 6, 4 }, .{ 20, 20 }, .{ 45, 30 } }) |mn| try case(T, kind, mn[0], mn[1], run);
        // `zgejsv.f`'s `JOBV = 'J'` without `U`
        if (comptime isComplex(T)) for (std.meta.tags(Kind)) |kind| for ([_][2]usize{ .{ 6, 4 }, .{ 20, 20 }, .{ 45, 30 } }) |mn| {
            try case(T, kind, mn[0], mn[1], .{ .joba = .c, .jobu = .none, .jobv = .accumulate, .options = .{} });
        };
    }
}

test "gejsv: zero matrix, bad arguments" {
    const al = testing.allocator;
    var a: [6]f64 = @splat(0);
    var sva: [2]f64 = undefined;
    var u: [6]f64 = undefined;
    var v: [4]f64 = undefined;
    const z = try precond.gejsv(al, check.io, f64, .c, .thin, .compute, .{}, 3, 2, &a, 3, &sva, &u, 3, &v, 2);
    try testing.expectEqual(@as(usize, 0), z.rank);
    try testing.expectEqual(@as(f64, 1), u[0]);
    const e = testing.expectError;
    try e(error.TooManyColumns, precond.gejsv(al, check.io, f64, .c, .none, .none, .{}, 2, 3, &a, 2, &sva, &u, 3, &v, 2));
    try e(error.AccumulateNeedsU, precond.gejsv(al, check.io, f64, .c, .none, .accumulate, .{}, 3, 2, &a, 3, &sva, &u, 3, &v, 2));
    try e(error.LeadingDimensionTooSmall, precond.gejsv(al, check.io, f64, .c, .none, .none, .{}, 3, 2, &a, 2, &sva, &u, 3, &v, 2));
}
