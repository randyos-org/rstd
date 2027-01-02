//! `../qz_complex_deflate.zig`'s aggressive early deflation of the complex
//! QZ: the equivalence, the form, the counts, and a negligible spike
//! deflating the whole window.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const qz_complex_deflate = @import("../qz_complex_deflate.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;
const Float = types.Float;

/// `x y wᴴ` against `m`: the largest entry of the difference.
fn residual(comptime T: type, al: std.mem.Allocator, x: Mat(T), y: Mat(T), w: Mat(T), m: Mat(T)) !Float(T) {
    const n = m.rows;
    const t = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, t);
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mul(T, x.get(i, p), y.get(p, j)));
        t.at(i, j).* = s;
    };
    var worst: Float(T) = 0;
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mul(T, t.get(i, p), ops.conj(T, w.get(j, p))));
        worst = @max(worst, ops.abs1(T, ops.sub(T, s, m.get(i, j))));
    };
    return worst;
}

fn deflateCase(comptime T: type, n: usize, ilo: usize, ihi: usize, nw: usize, spike: Float(T)) !qz_complex_deflate.Deflation {
    const F = Float(T);
    const al = testing.allocator;
    var mats: [8]Mat(T) = undefined;
    for (&mats) |*m| m.* = try ops.alloc(T, al, n, n);
    defer for (mats) |m| ops.free(T, al, m);
    const a0, const b0, const a, const b, const q, const z, const qc, const zc = mats;
    check.fill(T, a0.ptr[0 .. n * n], n + nw);
    check.fill(T, b0.ptr[0 .. n * n], 5 * n + nw);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi + 1))) a0.at(i, j).* = ops.zero(T);
        if (i > j) b0.at(i, j).* = ops.zero(T);
    };
    const kwtop = ihi + 1 - @min(nw, ihi + 1 - ilo);
    if (kwtop > ilo) a0.at(kwtop, kwtop - 1).* = ops.mulReal(T, a0.get(kwtop, kwtop - 1), spike);
    a.copyFrom(a0);
    b.copyFrom(b0);
    q.identity();
    z.identity();
    const ab = try al.alloc(T, 2 * n);
    defer al.free(ab);
    const d = try qz_complex_deflate.deflate(al, check.io, T, false, ilo, ihi, nw, a, b, q, z, ab[0..n], ab[n..], qc, zc);
    try testing.expect(d.ns + d.nd <= ihi + 1 - kwtop);
    const tol = 256 * std.math.floatEps(F) * @as(F, @floatFromInt(n)) * @max(auxiliary.normMax(T, a0), auxiliary.normMax(T, b0), 1);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1) try testing.expect(ops.abs1(T, a.get(i, j)) <= tol);
        if (i > j) try testing.expect(ops.abs1(T, b.get(i, j)) <= tol);
    };
    try testing.expect(try residual(T, al, q, a, z, a0) <= tol);
    try testing.expect(try residual(T, al, q, b, z, b0) <= tol);
    return d;
}

test "complex QZ aggressive early deflation: Q (A, B) Zᴴ is the pencil, a negligible spike deflates the window" {
    inline for (.{ types.Complex64, types.Complex32 }) |T| {
        const F = Float(T);
        // n, ilo, ihi (inclusive), nw
        for ([_][4]usize{ .{ 20, 0, 19, 4 }, .{ 40, 2, 37, 10 }, .{ 60, 0, 59, 16 } }) |c| {
            _ = try deflateCase(T, c[0], c[1], c[2], c[3], 1);
            const d = try deflateCase(T, c[0], c[1], c[2], c[3], std.math.floatEps(F) * std.math.floatEps(F));
            try testing.expectEqual(@min(c[3], c[2] + 1 - c[1]), d.nd);
        }
    }
}
