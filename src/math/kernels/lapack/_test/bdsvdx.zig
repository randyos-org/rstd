//! Tests: `bdsvdx` against `gesvd`'s singular values of the same `B`, its
//! vectors by `B v = σ u` and their orthonormality; `stevx` against `stebz`
//! and the QR algorithm through it.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const svd = @import("../svd.zig");
const bd = @import("../bdsvdx.zig");
const tridiagonal = @import("../stevx.zig");

const testing = std.testing;
const Uplo = types.Uplo;

const Kind = enum { random, zero_d, zero_e, both };

fn fail(comptime F: type, kind: Kind, uplo: Uplo, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("bdsvdx {s} {t} {t} n {d}: {s} {any}\n", .{ @typeName(F), kind, uplo, n, what, value });
    return error.TestUnexpectedResult;
}

fn bidiagonal(comptime F: type, kind: Kind, n: usize, d: []F, e: []F) void {
    check.fill(F, d, n * 3 + 1);
    check.fill(F, e, n * 3 + 2);
    if (n < 3) return;
    if (kind == .zero_d or kind == .both) d[n / 2] = 0;
    if (kind == .zero_e or kind == .both) e[n / 3] = 0;
}

/// `B` dense, column-major.
fn dense(comptime F: type, uplo: Uplo, n: usize, d: []const F, e: []const F, b: []F) void {
    @memset(b, 0);
    for (0..n) |i| b[i + i * n] = d[i];
    for (0..n -| 1) |i| {
        if (uplo == .u) b[i + (i + 1) * n] = e[i] else b[i + 1 + i * n] = e[i];
    }
}

fn case(comptime F: type, kind: Kind, uplo: Uplo, n: usize) !void {
    const al = testing.allocator;
    const ulp = std.math.floatEps(F);
    const d0 = try al.alloc(F, 2 * n);
    defer al.free(d0);
    const e0 = d0[n..][0..n -| 1];
    bidiagonal(F, kind, n, d0[0..n], e0);
    // `gesvd`'s values, descending
    const b = try al.alloc(F, n * n);
    defer al.free(b);
    dense(F, uplo, n, d0[0..n], e0, b);
    const bcopy = try al.dupe(F, b);
    defer al.free(bcopy);
    const sref = try al.alloc(F, n);
    defer al.free(sref);
    var none: [1]F = undefined;
    try svd.gesvd(al, check.io, F, .none, .none, n, n, bcopy, @max(n, 1), sref, &none, 1, &none, 1, null);
    var smax: F = 0;
    for (d0) |x| smax = @max(smax, @abs(x));
    const tol = 40 * @as(F, @floatFromInt(n + 1)) * ulp * @max(smax, 1);

    const d = try al.alloc(F, 2 * n);
    defer al.free(d);
    const e = d[n..][0..n -| 1];
    const s = try al.alloc(F, n);
    defer al.free(s);
    const ldz = 2 * n;
    const z = try al.alloc(F, ldz * (n + 1));
    defer al.free(z);

    // all, with vectors
    @memcpy(d, d0);
    const ns = try bd.bdsvdx(al, check.io, F, uplo, .compute, .all, n, d[0..n], e, s, z, ldz);
    if (ns != n) return fail(F, kind, uplo, n, "count", ns);
    for (s[0..n], sref) |x, y| if (@abs(x - y) > tol) return fail(F, kind, uplo, n, "value", .{ x, y });
    for (0..n -| 1) |i| if (s[i] < s[i + 1]) return fail(F, kind, uplo, n, "descending", i);
    // `B v = σ u`, `u` and `v` orthonormal
    for (0..n) |j| {
        const u = z[j * ldz ..][0..n];
        const v = z[j * ldz + n ..][0..n];
        for (0..n) |i| {
            var bv: F = 0;
            for (0..n) |k| bv += b[i + k * n] * v[k];
            if (@abs(bv - s[j] * u[i]) > tol) return fail(F, kind, uplo, n, "B v - s u", .{ j, i });
        }
        for (0..j + 1) |k| {
            var uu: F = 0;
            var vv: F = 0;
            for (0..n) |i| {
                uu += z[k * ldz + i] * u[i];
                vv += z[k * ldz + n + i] * v[i];
            }
            const want: F = if (k == j) 1 else 0;
            if (@abs(uu - want) > tol or @abs(vv - want) > tol) return fail(F, kind, uplo, n, "orthonormal", .{ j, k, uu, vv });
        }
    }
    if (n < 3) return;
    // the second to the second last largest
    @memcpy(d, d0);
    const ni = try bd.bdsvdx(al, check.io, F, uplo, .compute, .{ .indices = .{ .first = 1, .last = n - 2 } }, n, d[0..n], e, s, z, ldz);
    if (ni != n - 2) return fail(F, kind, uplo, n, "indices count", ni);
    for (s[0..ni], sref[1 .. n - 1]) |x, y| if (@abs(x - y) > tol) return fail(F, kind, uplo, n, "indices value", .{ x, y });
    // the values in an interval around `sref[1 .. n - 1]`, alone
    @memcpy(d, d0);
    const hi = (sref[0] + sref[1]) / 2;
    const lo = (sref[n - 2] + sref[n - 1]) / 2;
    if (sref[0] - sref[1] > 8 * tol and sref[n - 2] - sref[n - 1] > 8 * tol) {
        const nv = try bd.bdsvdx(al, check.io, F, uplo, .none, .{ .values = .{ .lo = lo, .hi = hi } }, n, d[0..n], e, s, z, ldz);
        if (nv != n - 2) return fail(F, kind, uplo, n, "values count", nv);
        for (s[0..nv], sref[1 .. n - 1]) |x, y| if (@abs(x - y) > tol) return fail(F, kind, uplo, n, "values value", .{ x, y });
    }
}

test "bdsvdx: gesvd's singular values, B v = σ u, every range, upper and lower, split at zeros" {
    inline for (.{ f32, f64 }) |F| {
        for ([_]Kind{ .random, .zero_d, .zero_e, .both }) |kind| for ([_]Uplo{ .u, .l }) |uplo| {
            for ([_]usize{ 1, 2, 3, 7, 16, 40 }) |n| try case(F, kind, uplo, n);
        };
    }
}

test "bdsvdx: bad ranges and uplo" {
    const al = testing.allocator;
    var d = [_]f64{ 1, 2, 3 };
    var e = [_]f64{ 1, 1 };
    var s: [3]f64 = undefined;
    var z: [6 * 4]f64 = undefined;
    try testing.expectError(error.EmptyInterval, bd.bdsvdx(al, check.io, f64, .u, .none, .{ .values = .{ .lo = 2, .hi = 1 } }, 3, &d, &e, &s, &z, 6));
    try testing.expectError(error.NegativeBound, bd.bdsvdx(al, check.io, f64, .u, .none, .{ .values = .{ .lo = -1, .hi = 1 } }, 3, &d, &e, &s, &z, 6));
    try testing.expectError(error.IndexOutOfRange, bd.bdsvdx(al, check.io, f64, .u, .none, .{ .indices = .{ .first = 1, .last = 3 } }, 3, &d, &e, &s, &z, 6));
    try testing.expectError(error.UnsupportedUplo, bd.bdsvdx(al, check.io, f64, .v, .none, .all, 3, &d, &e, &s, &z, 6));
    try testing.expectError(error.SliceTooShort, bd.bdsvdx(al, check.io, f64, .u, .compute, .all, 3, &d, &e, &s, z[0..20], 6));
}

test "stevx: stebz's eigenvalues and the QR algorithm's, ascending, Z orthonormal" {
    const al = testing.allocator;
    const F = f64;
    const n = 12;
    var d: [n]F = undefined;
    var e: [n - 1]F = undefined;
    check.fill(F, &d, 5);
    check.fill(F, &e, 6);
    var w: [2][n]F = undefined;
    var z: [2][n * n]F = undefined;
    var ifail: [n]usize = undefined;
    // `abstol <= 0` takes the QR algorithm, else bisection
    for ([_]F{ 0, 2 * std.math.floatMin(F) }, 0..) |abstol, k| {
        var dd = d;
        var ee = e;
        const r = try tridiagonal.stevx(al, check.io, F, .compute, .all, n, &dd, &ee, abstol, &w[k], &z[k], n, &ifail);
        try testing.expectEqual(n, r.count);
        try testing.expectEqual(0, r.unconverged);
        for (0..n - 1) |i| try testing.expect(w[k][i] <= w[k][i + 1]);
        for (0..n) |i| for (0..n) |j| {
            var dot: F = 0;
            for (0..n) |r_| dot += z[k][r_ + i * n] * z[k][r_ + j * n];
            try testing.expectApproxEqAbs(@as(F, if (i == j) 1 else 0), dot, 1e-12);
        };
    }
    for (w[0], w[1]) |x, y| try testing.expectApproxEqAbs(x, y, 1e-12);
    // a middle slice by index, values alone
    var dd = d;
    var ee = e;
    var none: [1]F = undefined;
    const r = try tridiagonal.stevx(al, check.io, F, .none, .{ .indices = .{ .first = 3, .last = 7 } }, n, &dd, &ee, 0, &w[1], &none, 1, &ifail);
    try testing.expectEqual(5, r.count);
    for (w[1][0..5], w[0][3..8]) |x, y| try testing.expectApproxEqAbs(y, x, 1e-12);
}
