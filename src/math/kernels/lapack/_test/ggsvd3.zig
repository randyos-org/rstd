//! Tests: `ggsvd3`'s `Uᴴ A Q = D1 [0 R]` and `Vᴴ B Q = D2 [0 R]`, `U`, `V`,
//! `Q` unitary, `alpha² + beta² = 1`, and `order` sorting `alpha`, real
//! and complex.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const sv = @import("../ggsvd3.zig");

const testing = std.testing;
const Float = types.Float;

fn fail(comptime T: type, m: usize, p: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("ggsvd3 {s} {d} {d} {d}: {s} {any}\n", .{ @typeName(T), m, p, n, what, value });
    return error.TestUnexpectedResult;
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

/// `D1`'s or `D2`'s `(i, t)`: `D1` the identity's first `k` rows then
/// `alpha`, `D2` `beta` from column `k` on.
fn dEntry(first: bool, i: usize, t: usize, ab: anytype, k: usize) @TypeOf(ab[0]) {
    if (first) {
        if (i != t) return 0;
        return if (i < k) 1 else ab[i];
    }
    return if (t == k + i) ab[k + i] else 0;
}

/// `max |Xᴴ M Q - D [0 R]|`, `R` in `rr`'s last `kl` columns.
fn residual(comptime T: type, first: bool, r: usize, n: usize, x: []const T, mm: []const T, q: []const T, kl: usize, rr: []const T, ldr: usize, ab: []const Float(T), k: usize) Float(T) {
    var worst: Float(T) = 0;
    for (0..r) |i| for (0..n) |j| {
        var s = ops.zero(T);
        for (0..r) |a| for (0..n) |b| {
            s = ops.add(T, s, ops.mul(T, ops.mulConj(T, x[a + i * r], mm[a + b * r]), q[b + j * n]));
        };
        var want = ops.zero(T);
        if (j >= n - kl) for (0..kl) |t| {
            want = ops.add(T, want, ops.mulReal(T, rr[t + j * ldr], dEntry(first, i, t, ab, k)));
        };
        worst = @max(worst, ops.abs(T, ops.sub(T, s, want)));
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
    const ab = try al.alloc(F, 3 * n);
    defer al.free(ab);
    const alpha = ab[0..n];
    const beta = ab[n .. 2 * n];
    const sorted = ab[2 * n ..];
    check.fill(T, a0, m * 7 + n);
    check.fill(T, b0, p * 11 + n);
    @memcpy(a, a0);
    @memcpy(b, b0);
    const order = try al.alloc(usize, n);
    defer al.free(order);
    const r = try sv.ggsvd3(al, check.io, T, .compute, .compute, .compute, m, n, p, a, m, b, p, alpha, beta, u, m, v, p, q, n, order);
    const k = r.k;
    const l = r.l;
    const kl = k + l;
    if (kl != @min(m + p, n)) return fail(T, m, p, n, "k + l", r);
    const tol = (if (F == f32) 2e5 else 2000) * @as(F, @floatFromInt(@max(m, p, n))) * std.math.floatEps(F);
    for ([_][]const T{ u, v, q }, [_]usize{ m, p, n }) |o, dd| if (unitary(T, dd, o) > tol) return fail(T, m, p, n, "unitary", dd);
    for (k..kl) |i| if (@abs(alpha[i] * alpha[i] + beta[i] * beta[i] - 1) > tol) return fail(T, m, p, n, "alpha² + beta²", i);
    // `R` in `A`'s first `k + l` rows' last `k + l` columns (`m >= k + l` here)
    const ea = residual(T, true, m, n, u, a0, q, kl, a, m, alpha, k);
    const eb = residual(T, false, p, n, v, b0, q, kl, a, m, beta, k);
    if (ea > tol or eb > tol) return fail(T, m, p, n, "forms", .{ ea, eb });
    // `order` sorts `alpha[k..]` descending
    @memcpy(sorted, alpha);
    for (k..k + @min(l, m - k)) |i| mem.swap(F, &sorted[i], &sorted[order[i]]);
    for (k..k + @min(l, m - k) -| 1) |i| if (sorted[i] < sorted[i + 1]) return fail(T, m, p, n, "order", i);
}

test "ggsvd3: Uᴴ A Q = D1 [0 R], Vᴴ B Q = D2 [0 R], alpha² + beta² = 1, order sorting alpha" {
    inline for (.{ f64, types.Complex64 }) |T| for ([_][3]usize{ .{ 6, 4, 5 }, .{ 7, 7, 4 }, .{ 9, 3, 6 }, .{ 5, 5, 5 } }) |s| try case(T, s[0], s[1], s[2]);
}
