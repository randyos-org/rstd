//! Tests: `ggsvp3`'s `Uᴴ A Q` and `Vᴴ B Q` against its results, `U`, `V`,
//! `Q` unitary, the forms' zeros, `k + l` the rank of `[A; B]`, real and
//! complex.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const vp = @import("../ggsvp3.zig");

const testing = std.testing;
const Float = types.Float;

fn fail(comptime T: type, m: usize, p: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("ggsvp3 {s} {d} {d} {d}: {s} {any}\n", .{ @typeName(T), m, p, n, what, value });
    return error.TestUnexpectedResult;
}

/// `max |Xᴴ M Y - R|`, `X` `r x r`, `M` `r x n`, `Y` `n x n`.
fn form(comptime T: type, r: usize, n: usize, x: []const T, mm: []const T, y: []const T, res: []const T) Float(T) {
    var worst: Float(T) = 0;
    for (0..r) |i| for (0..n) |j| {
        var s = ops.zero(T);
        for (0..r) |a| for (0..n) |b| {
            s = ops.add(T, s, ops.mul(T, ops.mulConj(T, x[a + i * r], mm[a + b * r]), y[b + j * n]));
        };
        worst = @max(worst, ops.abs(T, ops.sub(T, s, res[i + j * r])));
    };
    return worst;
}

fn unitary(comptime T: type, n: usize, x: []const T) Float(T) {
    var worst: Float(T) = 0;
    for (0..n) |i| for (0..n) |j| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mulConj(T, x[p + i * n], x[p + j * n]));
        worst = @max(worst, ops.abs(T, ops.sub(T, s, ops.scalar(T, if (i == j) 1 else 0))));
    };
    return worst;
}

fn case(comptime T: type, m: usize, p: usize, n: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const buf = try al.alloc(T, 2 * m * n + 2 * p * n + m * m + p * p + n * n);
    defer al.free(buf);
    var off: usize = 0;
    const take = struct {
        fn f(bb: []T, o: *usize, len: usize) []T {
            defer o.* += len;
            return bb[o.*..][0..len];
        }
    }.f;
    const a0 = take(buf, &off, m * n);
    const a = take(buf, &off, m * n);
    const b0 = take(buf, &off, p * n);
    const b = take(buf, &off, p * n);
    const u = take(buf, &off, m * m);
    const v = take(buf, &off, p * p);
    const q = take(buf, &off, n * n);
    check.fill(T, a0, m * 3 + n);
    check.fill(T, b0, p * 5 + n);
    @memcpy(a, a0);
    @memcpy(b, b0);
    const eps = std.math.floatEps(F);
    var anorm: F = 0;
    var bnorm: F = 0;
    for (a0) |x| anorm = @max(anorm, ops.abs(T, x));
    for (b0) |x| bnorm = @max(bnorm, ops.abs(T, x));
    const mx = @as(F, @floatFromInt(@max(m, p, n)));
    const r = try vp.ggsvp3(al, check.io, T, true, true, true, m, p, n, a, m, b, p, mx * anorm * eps, mx * bnorm * eps, u, m, v, p, q, n);
    if (r.k + r.l != @min(m + p, n)) return fail(T, m, p, n, "k + l", r);
    const tol = 50 * mx * eps * @max(anorm, bnorm, 1);
    for ([_][]const T{ u, v, q }, [_]usize{ m, p, n }) |o, d| if (unitary(T, d, o) > 50 * mx * eps) return fail(T, m, p, n, "unitary", d);
    if (form(T, m, n, u, a0, q, a) > tol) return fail(T, m, p, n, "Uᴴ A Q", form(T, m, n, u, a0, q, a));
    if (form(T, p, n, v, b0, q, b) > tol) return fail(T, m, p, n, "Vᴴ B Q", form(T, p, n, v, b0, q, b));
    const k = r.k;
    const l = r.l;
    // `B`: only its first `l` rows' last `l` columns, upper triangular
    for (0..n) |j| for (0..p) |i| {
        const inside = i < l and j >= n - l and i <= j - (n - l);
        if (!inside and !ops.isZero(T, b[i + j * p])) return fail(T, m, p, n, "B's zeros", .{ i, j });
    };
    // `A`: zero left of column `n - k - l`, below row `k + l`, and its
    // rows past `k` left of column `n - l`
    for (0..n) |j| for (0..m) |i| {
        const zero = j < n - k - l or i >= k + l or (i >= k and j < n - l);
        if (zero and !ops.isZero(T, a[i + j * m])) return fail(T, m, p, n, "A's zeros", .{ i, j });
    };
    // `tgsja`'s diagonals real
    if (comptime types.isComplex(T)) {
        for (0..l) |i| if (b[i + (n - l + i) * p].im != 0) return fail(T, m, p, n, "B's diagonal real", i);
        for (0..@min(l, m -| k)) |i| if (a[k + i + (n - l + i) * m].im != 0) return fail(T, m, p, n, "A's diagonal real", i);
    }
}

test "ggsvp3: Uᴴ A Q and Vᴴ B Q in tgsja's form, k + l the rank" {
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| for ([_][3]usize{ .{ 5, 4, 6 }, .{ 6, 6, 4 }, .{ 3, 8, 5 }, .{ 7, 2, 5 }, .{ 1, 1, 3 } }) |s| try case(T, s[0], s[1], s[2]);
}
