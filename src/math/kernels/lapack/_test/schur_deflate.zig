//! `../schur_deflate.zig`'s aggressive early deflation, real and complex:
//! the similarity, the counts, a negligible spike deflating the window, and
//! the shifts' order.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const schur_deflate = @import("../schur_deflate.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;
const Float = types.Float;
const isComplex = types.isComplex;

fn product(comptime T: type, out: Mat(T), x: Mat(T), y: Mat(T), yh: bool) void {
    const n = out.rows;
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mul(T, x.get(i, p), if (yh) ops.conj(T, y.get(j, p)) else y.get(p, j)));
        out.at(i, j).* = s;
    };
}

/// `spike` scales the window's coupling `a(kwtop, kwtop - 1)`.
fn deflateCase(comptime T: type, n: usize, ilo: usize, ihi: usize, nw: usize, spike: Float(T)) !schur_deflate.Deflation {
    const F = Float(T);
    const al = testing.allocator;
    const h0 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, h0);
    check.fill(T, h0.ptr[0 .. n * n], n + nw);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi))) h0.at(i, j).* = ops.zero(T);
    };
    const kwtop = ihi - @min(nw, ihi - ilo, (n - 3) / 3);
    if (kwtop > ilo) h0.at(kwtop, kwtop - 1).* = ops.mulReal(T, h0.get(kwtop, kwtop - 1), spike);
    const a = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, a);
    a.copyFrom(h0);
    const z = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, z);
    z.identity();
    const sc = try al.alloc(T, n);
    defer al.free(sc);
    const sr = try al.alloc(F, 2 * n);
    defer al.free(sr);
    const s: schur_deflate.Values(T) = if (comptime isComplex(T)) sc else .{ .re = sr[0..n], .im = sr[n..] };
    const d = try schur_deflate.deflate(al, check.io, T, true, a, z, s, ilo, ihi, nw);
    try testing.expect(d.ns + d.nd <= ihi - kwtop);
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        a.at(i, j).* = ops.zero(T);
    };
    const t1 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, t1);
    const t2 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, t2);
    product(T, t1, z, a, false);
    product(T, t2, t1, z, true);
    const tol = 128 * std.math.floatEps(F) * @sqrt(8 * @as(F, @floatFromInt(n))) * @max(auxiliary.normMax(T, h0), 1);
    for (0..n) |j| for (0..n) |i| {
        try testing.expect(ops.abs(T, ops.sub(T, t2.get(i, j), h0.get(i, j))) <= tol);
    };
    // the shifts, when some are left, largest first (`|re| + |im|`, real
    // pairs counted once)
    if (d.nd > 0 and d.ns > 1) {
        var k = ihi - d.nd - d.ns;
        while (k + 1 < ihi - d.nd) : (k += 1) {
            if (comptime isComplex(T)) {
                try testing.expect(ops.abs1(T, s[k]) >= ops.abs1(T, s[k + 1]));
            } else {
                const m0 = @abs(s.re[k]) + @abs(s.im[k]);
                const m1 = @abs(s.re[k + 1]) + @abs(s.im[k + 1]);
                try testing.expect(m0 >= m1 * (1 - 1e-3) or s.im[k] != 0);
            }
        }
    }
    return d;
}

test "aggressive early deflation, real and complex: Z A Zᴴ = H, a negligible spike deflates the window" {
    inline for (.{ f64, f32, types.Complex64, types.Complex32 }) |T| {
        const F = Float(T);
        // n, ilo, ihi, nw
        for ([_][4]usize{ .{ 30, 0, 30, 4 }, .{ 60, 2, 58, 10 }, .{ 100, 0, 100, 18 }, .{ 100, 5, 95, 30 } }) |c| {
            _ = try deflateCase(T, c[0], c[1], c[2], c[3], 1);
            const d = try deflateCase(T, c[0], c[1], c[2], c[3], std.math.floatEps(F) * std.math.floatEps(F));
            try testing.expectEqual(@min(c[3], c[2] - c[1], (c[0] - 3) / 3), d.nd);
        }
    }
}
