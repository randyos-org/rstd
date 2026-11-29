//! Tests: `ggsvd3`'s `Uᵀ A Q = D1 [0 R]` and `Vᵀ B Q = D2 [0 R]`, `U`, `V`,
//! `Q` orthogonal, `alpha² + beta² = 1`, and `order` sorting `alpha`.

const std = @import("std");
const check = @import("../../blas/_test/check.zig");
const sv = @import("../ggsvd3.zig");

const testing = std.testing;

fn fail(comptime F: type, m: usize, p: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("ggsvd3 {s} {d} {d} {d}: {s} {any}\n", .{ @typeName(F), m, p, n, what, value });
    return error.TestUnexpectedResult;
}

fn orthogonal(comptime F: type, n: usize, x: []const F) F {
    var worst: F = 0;
    for (0..n) |i| for (0..n) |j| {
        var s: F = 0;
        for (0..n) |p| s += x[p + i * n] * x[p + j * n];
        worst = @max(worst, @abs(s - @as(F, if (i == j) 1 else 0)));
    };
    return worst;
}

/// `max |Xᵀ M Q - D [0 R]|`, `D`'s rows by `d(i, t)`.
fn residual(comptime F: type, r: usize, n: usize, x: []const F, mm: []const F, q: []const F, kl: usize, rr: []const F, ldr: usize, comptime d: fn (usize, usize, []const F, usize) F, ab: []const F, k: usize) F {
    var worst: F = 0;
    for (0..r) |i| for (0..n) |j| {
        var s: F = 0;
        for (0..r) |a| for (0..n) |b| {
            s += x[a + i * r] * mm[a + b * r] * q[b + j * n];
        };
        // `[0 R]`'s column `j`: `R`'s column `j - (n - kl)`
        var want: F = 0;
        if (j >= n - kl) for (0..kl) |t| {
            want += d(i, t, ab, k) * rr[t + j * ldr];
        };
        worst = @max(worst, @abs(s - want));
    };
    return worst;
}

fn d1(i: usize, t: usize, alpha: []const f64, k: usize) f64 {
    if (i != t) return 0;
    return if (i < k) 1 else alpha[i];
}

fn d2(i: usize, t: usize, beta: []const f64, k: usize) f64 {
    return if (t == k + i) beta[k + i] else 0;
}

fn case(m: usize, p: usize, n: usize) !void {
    const F = f64;
    const al = testing.allocator;
    const buf = try al.alloc(F, 2 * m * n + 2 * p * n + m * m + p * p + n * n + 2 * n);
    defer al.free(buf);
    var off: usize = 0;
    const take = struct {
        fn f(bb: []F, o: *usize, len: usize) []F {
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
    const alpha = take(buf, &off, n);
    const beta = take(buf, &off, n);
    check.fill(F, a0, m * 7 + n);
    check.fill(F, b0, p * 11 + n);
    @memcpy(a, a0);
    @memcpy(b, b0);
    const order = try al.alloc(usize, n);
    defer al.free(order);
    const r = try sv.ggsvd3(al, check.io, F, .compute, .compute, .compute, m, n, p, a, m, b, p, alpha, beta, u, m, v, p, q, n, order);
    const k = r.k;
    const l = r.l;
    const kl = k + l;
    if (kl != @min(m + p, n)) return fail(F, m, p, n, "k + l", r);
    const tol = 2000 * @as(F, @floatFromInt(@max(m, p, n))) * std.math.floatEps(F);
    for ([_][]const F{ u, v, q }, [_]usize{ m, p, n }) |o, dd| if (orthogonal(F, dd, o) > tol) return fail(F, m, p, n, "orthogonal", dd);
    for (k..kl) |i| if (@abs(alpha[i] * alpha[i] + beta[i] * beta[i] - 1) > tol) return fail(F, m, p, n, "alpha² + beta²", i);
    // `R` in `A`'s first `k + l` rows' last `k + l` columns (`m >= k + l` here)
    const ea = residual(F, m, n, u, a0, q, kl, a, m, d1, alpha, k);
    const eb = residual(F, p, n, v, b0, q, kl, a, m, d2, beta, k);
    if (ea > tol or eb > tol) return fail(F, m, p, n, "forms", .{ ea, eb });
    // `order` sorts `alpha[k..]` descending
    var sorted = try al.dupe(F, alpha);
    defer al.free(sorted);
    for (k..k + @min(l, m - k)) |i| std.mem.swap(F, &sorted[i], &sorted[order[i]]);
    for (k..k + @min(l, m - k) -| 1) |i| if (sorted[i] < sorted[i + 1]) return fail(F, m, p, n, "order", i);
}

test "ggsvd3: Uᵀ A Q = D1 [0 R], Vᵀ B Q = D2 [0 R], alpha² + beta² = 1, order sorting alpha" {
    for ([_][3]usize{ .{ 6, 4, 5 }, .{ 7, 7, 4 }, .{ 9, 3, 6 }, .{ 5, 5, 5 } }) |s| try case(s[0], s[1], s[2]);
}
