//! `../qz_complex_sweep.zig`'s multishift QZ sweep: the equivalence it is,
//! the Hessenberg-triangular form it keeps, and that it moves the pencil.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const qz_complex_sweep = @import("../qz_complex_sweep.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;
const Float = types.Float;

/// `x y wᴴ` against `m` over `lo..hi`: the largest entry of the difference.
fn residual(comptime T: type, al: std.mem.Allocator, x: Mat(T), y: Mat(T), w: Mat(T), m: Mat(T), lo: usize, hi: usize) !Float(T) {
    const k = hi - lo;
    const t = try ops.alloc(T, al, k, k);
    defer ops.free(T, al, t);
    for (0..k) |j| for (0..k) |i| {
        var s = ops.zero(T);
        for (0..k) |p| s = ops.add(T, s, ops.mul(T, x.get(lo + i, lo + p), y.get(lo + p, lo + j)));
        t.at(i, j).* = s;
    };
    var worst: Float(T) = 0;
    for (0..k) |j| for (0..k) |i| {
        var s = ops.zero(T);
        for (0..k) |p| s = ops.add(T, s, ops.mul(T, t.get(i, p), ops.conj(T, w.get(lo + j, lo + p))));
        worst = @max(worst, ops.abs1(T, ops.sub(T, s, m.get(lo + i, lo + j))));
    };
    return worst;
}

fn sweepCase(comptime T: type, n: usize, ilo: usize, ihi: usize, ns: usize, eigvals_only: bool) !void {
    const F = Float(T);
    const al = testing.allocator;
    var mats: [6]Mat(T) = undefined;
    for (&mats) |*m| m.* = try ops.alloc(T, al, n, n);
    defer for (mats) |m| ops.free(T, al, m);
    const a0, const b0, const a, const b, const q, const z = mats;
    check.fill(T, a0.ptr[0 .. n * n], n + ns);
    check.fill(T, b0.ptr[0 .. n * n], 3 * n + ns);
    for (0..n) |j| for (0..n) |i| {
        // Hessenberg-triangular, split at the block's edges
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi + 1))) a0.at(i, j).* = ops.zero(T);
        if (i > j) b0.at(i, j).* = ops.zero(T);
    };
    a.copyFrom(a0);
    b.copyFrom(b0);
    q.identity();
    z.identity();
    const alpha = try al.alloc(T, 2 * ns);
    defer al.free(alpha);
    check.fill(T, alpha, 7 + ns);
    for (alpha[ns..]) |*x| x.* = ops.add(T, x.*, ops.scalar(T, 2));
    const nblock = ns + 6;
    const qc = try ops.alloc(T, al, nblock, nblock);
    defer ops.free(T, al, qc);
    const zc = try ops.alloc(T, al, nblock, nblock);
    defer ops.free(T, al, zc);
    try qz_complex_sweep.sweep(al, check.io, T, eigvals_only, ilo, ihi, alpha[0..ns], alpha[ns..], a, b, q, z, qc, zc);
    const lo = if (eigvals_only) ilo else 0;
    const hi = if (eigvals_only) ihi + 1 else n;
    const tol = 256 * std.math.floatEps(F) * @as(F, @floatFromInt(n)) * @max(auxiliary.normMax(T, a0), auxiliary.normMax(T, b0), 1);
    for (lo..hi) |j| for (lo..hi) |i| {
        if (i > j + 1) try testing.expect(ops.abs1(T, a.get(i, j)) <= tol);
        if (i > j) try testing.expect(ops.abs1(T, b.get(i, j)) <= tol);
    };
    try testing.expect(try residual(T, al, q, a, z, a0, lo, hi) <= tol);
    try testing.expect(try residual(T, al, q, b, z, b0, lo, hi) <= tol);
    // and it did something: the shifts moved through the block
    var moved: Float(T) = 0;
    for (lo..hi) |j| for (lo..hi) |i| {
        moved = @max(moved, ops.abs1(T, ops.sub(T, a.get(i, j), a0.get(i, j))));
    };
    try testing.expect(moved > 100 * tol);
}

test "complex QZ multishift sweep: Q (A, B) Zᴴ is the pencil, Hessenberg-triangular kept" {
    inline for (.{ types.Complex64, types.Complex32 }) |T| {
        // n, ilo, ihi (inclusive), shifts
        for ([_][4]usize{ .{ 20, 0, 19, 2 }, .{ 40, 0, 39, 4 }, .{ 60, 3, 55, 8 }, .{ 100, 0, 99, 12 } }) |c| {
            for ([_]bool{ false, true }) |only| try sweepCase(T, c[0], c[1], c[2], c[3], only);
        }
    }
}
