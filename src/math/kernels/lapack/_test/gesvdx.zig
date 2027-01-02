//! Tests: `gesvdx` against `gesvd`'s singular values of the same `A`, its
//! vectors by `A v = σ u` and their orthonormality, every range, tall,
//! square and wide.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const svd = @import("../svd.zig");
const sx = @import("../gesvdx.zig");

const testing = std.testing;
const Float = types.Float;

fn fail(comptime T: type, m: usize, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("gesvdx {s} {d} x {d}: {s} {any}\n", .{ @typeName(T), m, n, what, value });
    return error.TestUnexpectedResult;
}

fn case(comptime T: type, m: usize, n: usize) !void {
    const al = testing.allocator;
    const F = Float(T);
    const minmn = @min(m, n);
    const a0 = try al.alloc(T, m * n);
    defer al.free(a0);
    check.fill(T, a0, m * 7 + n);
    const a = try al.dupe(T, a0);
    defer al.free(a);
    const sref = try al.alloc(F, minmn);
    defer al.free(sref);
    var none: [1]T = undefined;
    try svd.gesvd(al, check.io, T, .none, .none, m, n, a, m, sref, &none, 1, &none, 1, null);
    const tol = 60 * @as(F, @floatFromInt(@max(m, n))) * std.math.floatEps(F) * @max(sref[0], 1);
    const s = try al.alloc(F, minmn);
    defer al.free(s);
    const u = try al.alloc(T, m * minmn);
    defer al.free(u);
    const vt = try al.alloc(T, minmn * n);
    defer al.free(vt);

    // all, with vectors
    @memcpy(a, a0);
    const count = try sx.gesvdx(al, check.io, T, .compute, .compute, .all, m, n, a, m, s, u, m, vt, minmn);
    if (count != minmn) return fail(T, m, n, "count", count);
    for (s, sref) |x, y| if (@abs(x - y) > tol) return fail(T, m, n, "value", .{ x, y });
    for (0..count) |j| {
        // `A v_j - s_j u_j`, `v_j` the conjugated row `j` of `vt`
        for (0..m) |i| {
            var av = ops.zero(T);
            for (0..n) |k| av = ops.add(T, av, ops.mul(T, a0[i + k * m], ops.conj(T, vt[j + k * minmn])));
            const r = ops.sub(T, av, ops.mulReal(T, u[i + j * m], s[j]));
            if (ops.abs1(T, r) > tol) return fail(T, m, n, "A v - s u", .{ j, i });
        }
        for (0..j + 1) |k| {
            var uu = ops.zero(T);
            for (0..m) |i| uu = ops.add(T, uu, ops.mulConj(T, u[i + k * m], u[i + j * m]));
            var vv = ops.zero(T);
            for (0..n) |i| vv = ops.add(T, vv, ops.mulConj(T, vt[j + i * minmn], vt[k + i * minmn]));
            const want = ops.scalar(T, if (k == j) 1 else 0);
            if (ops.abs1(T, ops.sub(T, uu, want)) > tol or ops.abs1(T, ops.sub(T, vv, want)) > tol) return fail(T, m, n, "orthonormal", .{ j, k });
        }
    }
    if (minmn < 3) return;
    // the second to the second last largest, vectors in their slots
    @memcpy(a, a0);
    const ni = try sx.gesvdx(al, check.io, T, .compute, .compute, .{ .indices = .{ .first = 1, .last = minmn - 2 } }, m, n, a, m, s, u, m, vt, minmn);
    if (ni != minmn - 2) return fail(T, m, n, "indices count", ni);
    for (s[0..ni], sref[1 .. minmn - 1]) |x, y| if (@abs(x - y) > tol) return fail(T, m, n, "indices value", .{ x, y });
    // an interval around the same, values alone
    if (sref[0] - sref[1] > 8 * tol and sref[minmn - 2] - sref[minmn - 1] > 8 * tol) {
        @memcpy(a, a0);
        const hi = (sref[0] + sref[1]) / 2;
        const lo = (sref[minmn - 2] + sref[minmn - 1]) / 2;
        const nv = try sx.gesvdx(al, check.io, T, .none, .none, .{ .values = .{ .lo = lo, .hi = hi } }, m, n, a, m, s, &none, 1, &none, 1);
        if (nv != minmn - 2) return fail(T, m, n, "values count", nv);
        for (s[0..nv], sref[1 .. minmn - 1]) |x, y| if (@abs(x - y) > tol) return fail(T, m, n, "values value", .{ x, y });
    }
}

test "gesvdx: gesvd's singular values, A v = σ u, every range, tall, square and wide" {
    // 40 x 9 and 9 x 40 take the QR (LQ) first
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| for ([_][2]usize{ .{ 1, 1 }, .{ 1, 4 }, .{ 5, 5 }, .{ 12, 7 }, .{ 7, 12 }, .{ 40, 9 }, .{ 9, 40 } }) |mn| try case(T, mn[0], mn[1]);
}

test "gesvdx: bad ranges, a NaN, short slices" {
    const al = testing.allocator;
    var a = [_]f64{ 1, 2, 3, 4, 5, 6 };
    var s: [2]f64 = undefined;
    var u: [6]f64 = undefined;
    var vt: [6]f64 = undefined;
    try testing.expectError(error.EmptyInterval, sx.gesvdx(al, check.io, f64, .none, .none, .{ .values = .{ .lo = 2, .hi = 1 } }, 3, 2, &a, 3, &s, &u, 3, &vt, 2));
    try testing.expectError(error.NegativeBound, sx.gesvdx(al, check.io, f64, .none, .none, .{ .values = .{ .lo = -1, .hi = 1 } }, 3, 2, &a, 3, &s, &u, 3, &vt, 2));
    try testing.expectError(error.IndexOutOfRange, sx.gesvdx(al, check.io, f64, .none, .none, .{ .indices = .{ .first = 0, .last = 2 } }, 3, 2, &a, 3, &s, &u, 3, &vt, 2));
    try testing.expectError(error.SliceTooShort, sx.gesvdx(al, check.io, f64, .compute, .none, .all, 3, 2, &a, 3, &s, u[0..5], 3, &vt, 2));
    a[4] = std.math.nan(f64);
    try testing.expectError(error.NanInA, sx.gesvdx(al, check.io, f64, .none, .none, .all, 3, 2, &a, 3, &s, &u, 3, &vt, 2));
}
