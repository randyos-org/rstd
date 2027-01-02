//! Tests: `gejsv` (#1026, #1029), as Reference-LAPACK 3.12.0's
//! `TESTING/EIG/ddrvbd.f` and `zdrvbd.f` check `?GEJSV`: the singular
//! values against `gesvd`'s, `A₀ V = U Σ`, `U` and `V` orthonormal, every
//! `JOBA`, `JOBU` and `JOBV` (`.accumulate` with `U`, and complex without),
//! with and without `JOBR`, `JOBT` and `JOBP`, random, graded,
//! rank-deficient, row-graded, orthogonal-column, mixed and orthonormally
//! mixed matrices, real and complex; the estimated route's third branch,
//! real and complex; bad arguments.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const precond = @import("../gejsv.zig");
const qr = @import("../qr.zig");

const testing = std.testing;
const Mat = ops.Mat;
const Float = types.Float;
const isComplex = types.isComplex;

/// `A`'s kinds: random; columns graded by `2^-2j`; rank deficient (every
/// third column a copy of the one before); rows graded by `2^-3i` and
/// columns by `2^-j`; orthogonal columns of graded norms (`R` almost
/// diagonal, the reference's `ALMORT`); `B diag(2^-2j) C` for random `B`,
/// `C`, ill conditioned past any diagonal scaling; `Q₁ Σ Q₂` for orthonormal
/// `Q₁`, `Q₂` and `σⱼ = eps^(j / 3(n - 1))`, ill conditioned past any
/// scaling of rows or columns (complex: the estimated route's third
/// branch, #1045); `climbed_r1`'s leading block, zeros past it (at 12 x 12
/// the real routine's third branch, #1069).
const Kind = enum { random, graded, deficient, rows, orthogonal, mixed, sandwich, climbed };

fn fail(comptime T: type, kind: Kind, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gejsv {s} {t} {d}x{d}: {s} {any}\n", .{ @typeName(T), kind, m, n, what, value });
    return error.TestUnexpectedResult;
}

fn pow2(comptime T: type, x: T, e: usize) T {
    return ops.mulReal(T, x, std.math.ldexp(@as(Float(T), 1), -@as(i32, @intCast(e))));
}

fn matrix(comptime T: type, kind: Kind, a: Mat(T)) !void {
    check.fill(T, a.slice(), a.rows * 17 + a.cols);
    if (kind == .sandwich) return sandwich(T, a, 3);
    if (kind == .climbed) {
        for (0..a.cols) |j| for (0..a.rows) |i| {
            const x: Float(T) = if (i < 12 and j < 12) @floatCast(climbed_r1[i][j]) else 0;
            a.at(i, j).* = ops.scalar(T, x);
        };
        return;
    }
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
        .random, .mixed, .sandwich, .climbed => {},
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

/// `Q₁ Σ Q₂`: `Q₁` (`m x n`) and `Q₂` (`n x n`) orthonormal, from `orgqr` on
/// random matrices; `σⱼ = eps^(j / den (n - 1))`.
fn sandwich(comptime T: type, a: Mat(T), den: usize) !void {
    const al = testing.allocator;
    const m = a.rows;
    const n = a.cols;
    const q1 = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, q1);
    const q2 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, q2);
    const tau = try al.alloc(T, n);
    defer al.free(tau);
    check.fill(T, q1.slice(), m * 11 + n);
    check.fill(T, q2.slice(), n * 13 + 5);
    for ([_]Mat(T){ q1, q2 }) |q| {
        try qr.geqrf(al, check.io, T, q.rows, n, q.slice(), q.ld, tau);
        try qr.orgqr(al, check.io, T, q.rows, n, n, q.slice(), q.ld, tau);
    }
    const F = Float(T);
    const eps = std.math.floatEps(F);
    for (0..n) |j| {
        const e: F = if (n > 1) @as(F, @floatFromInt(j)) / @as(F, @floatFromInt(den * (n - 1))) else 0;
        const s = @exp(e * @log(eps));
        for (0..m) |i| q1.at(i, j).* = ops.mulReal(T, q1.get(i, j), s);
    }
    lcheck.mul(T, false, q1, false, q2, a);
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

test "gejsv: the estimated route's third branch, both triangles ill conditioned, complex" {
    // both vectors, neither `JRACC` nor `ALMORT`: `zgejsv.f`'s third branch,
    // `condr1` and `condr2` past `sqrt(sqrt(nr))`. `Q₁ Σ Q₂` reaches it at
    // these gradings with 20% to spare (#1045); the real routine's `sqrt(nr)`
    // it does not (the second pivoted QR leaves `condr2` at 1 to 2.2), so the
    // real test below takes `climbed_r1`
    const run: Run = .{ .joba = .c, .jobu = .thin, .jobv = .compute, .options = .{} };
    const al = testing.allocator;
    const m = 150;
    const n = 100;
    inline for (.{ types.Complex32, types.Complex64 }, .{ 6, 8 }) |T, den| {
        const F = Float(T);
        const a = try ops.alloc(T, al, m, n);
        defer ops.free(T, al, a);
        try sandwich(T, a, den);
        const u = try ops.alloc(T, al, m, m);
        defer ops.free(T, al, u);
        const v = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, v);
        const sva = try al.alloc(F, n);
        defer al.free(sva);
        const r = try precond.gejsv(al, check.io, T, run.joba, run.jobu, run.jobv, run.options, m, n, a.slice(), a.ld, sva, u.slice(), u.ld, v.slice(), v.ld);
        const cond_ok = @sqrt(@sqrt(@as(F, @floatFromInt(r.rank))));
        if (!(r.condr1 >= cond_ok and r.condr2 >= cond_ok)) return fail(T, .sandwich, m, n, "third branch not reached", .{ r.condr1, r.condr2, cond_ok });
        try case(T, .sandwich, m, n, run);
    }
}

test "gejsv: the estimated route's third branch, both triangles ill conditioned, real" {
    // `dgejsv.f`'s third branch, `condr1` and `condr2` past `sqrt(nr)`:
    // `climbed_r1` reaches it with 25% to spare (#1069)
    const run: Run = .{ .joba = .c, .jobu = .thin, .jobv = .compute, .options = .{} };
    const al = testing.allocator;
    const n = 12;
    inline for (.{ f32, f64 }) |T| {
        const a = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, a);
        try matrix(T, .climbed, a);
        const u = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, u);
        const v = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, v);
        const sva = try al.alloc(T, n);
        defer al.free(sva);
        const r = try precond.gejsv(al, check.io, T, run.joba, run.jobu, run.jobv, run.options, n, n, a.slice(), a.ld, sva, u.slice(), u.ld, v.slice(), v.ld);
        const cond_ok = @sqrt(@as(T, @floatFromInt(r.rank)));
        if (!(r.condr1 >= cond_ok and r.condr2 >= cond_ok)) return fail(T, .climbed, n, n, "third branch not reached", .{ r.condr1, r.condr2, cond_ok });
        try case(T, .climbed, n, n, run);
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

/// The climbed `R₁` (`Kind.climbed`), row by row: an upper triangle
/// `geqp3` leaves unpivoted, whose transpose's `geqp3` factor is
/// ill conditioned too, so real `gejsv` reaches the third branch
/// (`condr1` 12.5, `condr2` 4.33 against `sqrt(12)`). Found by a scratch hill
/// climb from a 12 x 12 Kahan matrix (`c` 0.3, #1069); search again rather
/// than edit it.
const climbed_r1 = [12][12]f64{
    .{ 1.18565887209259300e0, -6.89618919370174400e-1, -6.05236079717732400e-1, -5.03210186806470600e-1, -5.48548638390183500e-1, -6.87338163097457500e-1, -2.11163108091050630e-1, -6.90629277010902600e-1, -6.92279500089801900e-1, -3.14632043705005470e-1, -1.38504997584981140e-1, -2.95733808587550800e-1 },
    .{ 0.00000000000000000e0, 9.63133184753707200e-1, -3.11686914873632650e-1, -3.10845821688342100e-1, -3.47905932352733000e-1, -3.39558537375932700e-1, -2.36437708072564800e-1, -3.33328587440329600e-1, -3.56545277471520870e-1, -4.10788122575493700e-1, -2.26619270410389180e-1, -2.46360488273409030e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 9.09998180000000100e-1, -2.69762046595627000e-1, -2.84848586897168200e-1, -2.46310159111423900e-1, -3.02491010236534300e-1, -2.51395876992946100e-1, -2.57465506999007800e-1, -1.56665685709300800e-1, -3.65771638873313040e-1, 1.57541123414666600e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 8.68082069035400700e-1, -1.98410762957633690e-1, -2.60025073798496760e-1, -2.15301488449433250e-1, -2.70977772669078960e-1, -2.19124832167120360e-1, -2.05856902292504030e-1, -1.76331650664437230e-1, -1.84929878746506300e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 8.28096687600000100e-1, -2.38284309251942800e-1, -2.53057887518909950e-1, -2.80798804203349700e-1, -2.81167614320670400e-1, -3.17562353983571130e-1, 3.21728533931919800e-1, -1.30717586092233080e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 7.87713126226979200e-1, -2.52999091724783400e-1, -2.10810928307300830e-1, -2.37269332666909720e-1, -1.99706314074250160e-1, -7.84720039828454100e-2, -1.23094631366392970e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 7.45842371069132200e-1, -2.15702943812370370e-1, -2.03392670353379880e-1, -8.40185479287550300e-2, -1.43507703885496300e-1, -5.30803251786368400e-2 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 7.12660870529338100e-1, -2.11142018013876200e-1, -1.79063323487799820e-1, -1.19398087214517720e-1, -1.65402227871678880e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 6.79983702954452000e-1, -1.78004585007729230e-1, -1.10938821253784400e-1, -9.77239907388548400e-2 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 6.54114495679460300e-1, -1.04893822798529600e-1, -1.21454272555674090e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 6.45173634419150500e-1, 1.58012188481819600e-1 },
    .{ 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 0.00000000000000000e0, 5.94774591477510600e-1 },
};
