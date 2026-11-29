//! Tests: `ggsvp3`'s `Uᵀ A Q` and `Vᵀ B Q` against its results, `U`, `V`,
//! `Q` orthogonal, the forms' zeros, `k + l` the rank of `[A; B]`.

const std = @import("std");
const check = @import("../../blas/_test/check.zig");
const vp = @import("../ggsvp3.zig");

const testing = std.testing;

fn fail(comptime F: type, m: usize, p: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("ggsvp3 {s} {d} {d} {d}: {s} {any}\n", .{ @typeName(F), m, p, n, what, value });
    return error.TestUnexpectedResult;
}

/// `max |Xᵀ M Y - R|`, `X` `r x r`, `M` `r x n`, `Y` `n x n`.
fn form(comptime F: type, r: usize, n: usize, x: []const F, mm: []const F, y: []const F, res: []const F) F {
    var worst: F = 0;
    for (0..r) |i| for (0..n) |j| {
        var s: F = 0;
        for (0..r) |a| for (0..n) |b| {
            s += x[a + i * r] * mm[a + b * r] * y[b + j * n];
        };
        worst = @max(worst, @abs(s - res[i + j * r]));
    };
    return worst;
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

fn case(comptime F: type, m: usize, p: usize, n: usize) !void {
    const al = testing.allocator;
    const buf = try al.alloc(F, 2 * m * n + 2 * p * n + m * m + p * p + n * n);
    defer al.free(buf);
    var off: usize = 0;
    const take = struct {
        fn f(b: []F, o: *usize, len: usize) []F {
            defer o.* += len;
            return b[o.*..][0..len];
        }
    }.f;
    const a0 = take(buf, &off, m * n);
    const a = take(buf, &off, m * n);
    const b0 = take(buf, &off, p * n);
    const b = take(buf, &off, p * n);
    const u = take(buf, &off, m * m);
    const v = take(buf, &off, p * p);
    const q = take(buf, &off, n * n);
    check.fill(F, a0, m * 3 + n);
    check.fill(F, b0, p * 5 + n);
    @memcpy(a, a0);
    @memcpy(b, b0);
    const eps = std.math.floatEps(F);
    var anorm: F = 0;
    var bnorm: F = 0;
    for (a0) |x| anorm = @max(anorm, @abs(x));
    for (b0) |x| bnorm = @max(bnorm, @abs(x));
    const mx = @as(F, @floatFromInt(@max(m, p, n)));
    const tola = mx * anorm * eps;
    const tolb = mx * bnorm * eps;
    const r = try vp.ggsvp3(al, check.io, F, true, true, true, m, p, n, a, m, b, p, tola, tolb, u, m, v, p, q, n);
    if (r.k + r.l != @min(m + p, n)) return fail(F, m, p, n, "k + l", r);
    const tol = 50 * mx * eps * @max(anorm, bnorm, 1);
    for ([_][]const F{ u, v, q }, [_]usize{ m, p, n }) |o, d| if (orthogonal(F, d, o) > 50 * mx * eps) return fail(F, m, p, n, "orthogonal", d);
    if (form(F, m, n, u, a0, q, a) > tol) return fail(F, m, p, n, "Uᵀ A Q", form(F, m, n, u, a0, q, a));
    if (form(F, p, n, v, b0, q, b) > tol) return fail(F, m, p, n, "Vᵀ B Q", form(F, p, n, v, b0, q, b));
    const k = r.k;
    const l = r.l;
    // `B`: only its first `l` rows' last `l` columns, upper triangular
    for (0..n) |j| for (0..p) |i| {
        const inside = i < l and j >= n - l and i <= j - (n - l);
        if (!inside and b[i + j * p] != 0) return fail(F, m, p, n, "B's zeros", .{ i, j });
    };
    // `A`: zero left of column `n - k - l`, below row `k + l`, and its
    // rows past `k` left of column `n - l`
    for (0..n) |j| for (0..m) |i| {
        const zero = j < n - k - l or i >= k + l or (i >= k and j < n - l);
        if (zero and a[i + j * m] != 0) return fail(F, m, p, n, "A's zeros", .{ i, j });
    };
}

test "ggsvp3: Uᵀ A Q and Vᵀ B Q in tgsja's form, k + l the rank" {
    inline for (.{ f32, f64 }) |F| for ([_][3]usize{ .{ 5, 4, 6 }, .{ 6, 6, 4 }, .{ 3, 8, 5 }, .{ 7, 2, 5 }, .{ 1, 1, 3 } }) |s| try case(F, s[0], s[1], s[2]);
}
