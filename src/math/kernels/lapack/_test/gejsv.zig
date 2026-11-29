//! Tests: `gejsv` (#1026), as Reference-LAPACK 3.12.0's
//! `TESTING/EIG/ddrvbd.f` checks `DGEJSV`: the singular values against
//! `gesvd`'s, `A₀ V = U Σ`, `U` and `V` orthonormal, every `JOBA`, `JOBU`
//! and `JOBV` (`.accumulate` with `U`), with and without `JOBR`, `JOBT` and
//! `JOBP`, random, graded and rank-deficient matrices; bad arguments.

const std = @import("std");
const types = @import("../../blas/types.zig");
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const precond = @import("../gejsv.zig");

const testing = std.testing;
const Mat = ops.Mat;

/// `A`'s kinds: random; columns graded by `2^-2j`; rank deficient (every
/// third column a copy of the one before); rows graded by `2^-3i` and
/// columns by `2^-j`; orthogonal columns of graded norms (`R` almost
/// diagonal, the reference's `ALMORT`); `B diag(2^-2j) C` for random `B`,
/// `C`, ill conditioned past any diagonal scaling.
const Kind = enum { random, graded, deficient, rows, orthogonal, mixed };

fn fail(comptime F: type, kind: Kind, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gejsv {s} {t} {d}x{d}: {s} {any}\n", .{ @typeName(F), kind, m, n, what, value });
    return error.TestUnexpectedResult;
}

fn matrix(comptime F: type, kind: Kind, a: Mat(F)) !void {
    check.fill(F, a.slice(), a.rows * 17 + a.cols);
    if (kind == .mixed) {
        const al = testing.allocator;
        const n = a.cols;
        const b = try ops.alloc(F, al, a.rows, n);
        defer ops.free(F, al, b);
        const c = try ops.alloc(F, al, n, n);
        defer ops.free(F, al, c);
        check.fill(F, b.slice(), n * 5 + 1);
        check.fill(F, c.slice(), n * 3 + 2);
        for (0..n) |j| for (0..n) |i| {
            c.at(i, j).* = std.math.ldexp(c.get(i, j), -@as(i32, @intCast(2 * i)));
        };
        lcheck.mul(F, false, b, false, c, a);
        return;
    }
    switch (kind) {
        .random, .mixed => {},
        .graded => for (0..a.cols) |j| for (0..a.rows) |i| {
            a.at(i, j).* = std.math.ldexp(a.get(i, j), -@as(i32, @intCast(2 * j)));
        },
        .deficient => for (0..a.cols) |j| {
            if (j % 3 == 2) for (0..a.rows) |i| {
                a.at(i, j).* = a.get(i, j - 1);
            };
        },
        .rows => for (0..a.cols) |j| for (0..a.rows) |i| {
            a.at(i, j).* = std.math.ldexp(a.get(i, j), -@as(i32, @intCast(3 * i + j)));
        },
        .orthogonal => for (0..a.cols) |j| for (0..a.rows) |i| {
            a.at(i, j).* = if (i == (j * 7 + 3) % a.rows) std.math.ldexp(@as(F, 1) + @as(F, @floatFromInt(j)), -@as(i32, @intCast(j))) else 0;
        },
    }
}

const Run = struct { joba: precond.Accuracy, jobu: precond.LeftVectors, jobv: precond.RightVectors, options: precond.Options };

fn case(comptime F: type, kind: Kind, m: usize, n: usize, run: Run) !void {
    const al = testing.allocator;
    const a0 = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a0);
    try matrix(F, kind, a0);
    const a = try ops.alloc(F, al, m, n);
    defer ops.free(F, al, a);
    a.copyFrom(a0);
    const u = try ops.alloc(F, al, m, m);
    defer ops.free(F, al, u);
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
    const r = try precond.gejsv(al, check.io, F, run.joba, run.jobu, run.jobv, run.options, m, n, a.slice(), a.ld, sva, u.slice(), u.ld, v.slice(), v.ld);
    const eps = std.math.floatEps(F);
    const nf: F = @floatFromInt(@max(m, n));
    const tol = 64 * nf * eps;
    const mx = want[0];
    const s = r.scale_num / r.scale_den;
    // the kept values; the cut ones are below `rank`'s threshold
    for (0..r.rank) |j| if (!(@abs(s * sva[j] - want[j]) <= tol * mx)) return fail(F, kind, m, n, "singular value", .{ run, j, s * sva[j], want[j] });
    const lsvec = run.jobu == .thin or run.jobu == .full;
    const rsvec = run.jobv == .compute or run.jobv == .accumulate;
    var good: usize = 0;
    for (sva[0..r.rank]) |x| good += @intFromBool(s * x > @sqrt(eps) * mx);
    if (lsvec) for (0..good) |p| for (0..good) |q| {
        var t: F = 0;
        for (0..m) |i| t += u.get(i, p) * u.get(i, q);
        if (!(@abs(t - @as(F, if (p == q) 1 else 0)) <= tol)) return fail(F, kind, m, n, "U orthonormal", .{ run, p, q, t });
    };
    if (rsvec) for (0..n) |p| for (0..n) |q| {
        if (p >= good or q >= good) continue;
        var t: F = 0;
        for (0..n) |i| t += v.get(i, p) * v.get(i, q);
        if (!(@abs(t - @as(F, if (p == q) 1 else 0)) <= tol)) return fail(F, kind, m, n, "V orthonormal", .{ run, p, q, t });
    };
    if (lsvec and rsvec) for (0..good) |j| for (0..m) |i| {
        var t: F = 0;
        for (0..n) |k| t += a0.get(i, k) * v.get(k, j);
        if (!(@abs(t - u.get(i, j) * s * sva[j]) <= tol * mx)) return fail(F, kind, m, n, "A V = U Σ", .{ run, i, j });
    };
}

test "gejsv: ddrvbd's checks, every job, random, graded and deficient, every real type" {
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
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for (runs) |run| for (std.meta.tags(Kind)) |kind| for ([_][2]usize{ .{ 1, 1 }, .{ 6, 4 }, .{ 20, 20 }, .{ 45, 30 } }) |mn| try case(F, kind, mn[0], mn[1], run);
    };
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
