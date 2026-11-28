//! `../real_deflate.zig`'s aggressive early deflation: the similarity, the
//! counts, a negligible spike deflating the whole window, and the shifts'
//! order.

const std = @import("std");
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const real_deflate = @import("../real_deflate.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;

fn product(comptime F: type, out: Mat(F), x: Mat(F), y: Mat(F), yt: bool) void {
    const n = out.rows;
    for (0..n) |j| for (0..n) |i| {
        var s: F = 0;
        for (0..n) |p| s += x.get(i, p) * (if (yt) y.get(j, p) else y.get(p, j));
        out.at(i, j).* = s;
    };
}

/// `spike` scales the window's coupling `a(kwtop, kwtop - 1)`.
fn deflateCase(comptime F: type, n: usize, ilo: usize, ihi: usize, nw: usize, spike: F) !real_deflate.Deflation {
    const al = testing.allocator;
    const h0 = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, h0);
    check.fill(F, h0.ptr[0 .. n * n], n + nw);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi))) h0.at(i, j).* = 0;
    };
    const kwtop = ihi - @min(nw, ihi - ilo, (n - 3) / 3);
    if (kwtop > ilo) h0.at(kwtop, kwtop - 1).* *= spike;
    const a = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, a);
    a.copyFrom(h0);
    const z = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, z);
    z.identity();
    const s_re = try al.alloc(F, n);
    defer al.free(s_re);
    const s_im = try al.alloc(F, n);
    defer al.free(s_im);
    const d = try real_deflate.deflate(al, check.io, F, true, a, z, s_re, s_im, ilo, ihi, nw);
    try testing.expect(d.ns + d.nd <= ihi - kwtop);
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        a.at(i, j).* = 0;
    };
    const t1 = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, t1);
    const t2 = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, t2);
    product(F, t1, z, a, false);
    product(F, t2, t1, z, true);
    const tol = 128 * std.math.floatEps(F) * @sqrt(8 * @as(F, @floatFromInt(n))) * @max(auxiliary.normMax(F, h0), 1);
    for (0..n) |j| for (0..n) |i| {
        try testing.expect(@abs(t2.get(i, j) - h0.get(i, j)) <= tol);
    };
    // the shifts, when some are left, largest first (pairs by their modulus)
    if (d.nd > 0 and d.ns > 1) {
        const lo = ihi - d.nd - d.ns;
        var k = lo;
        while (k + 1 < ihi - d.nd) : (k += 1) {
            const m0 = @abs(s_re[k]) + @abs(s_im[k]);
            const m1 = @abs(s_re[k + 1]) + @abs(s_im[k + 1]);
            try testing.expect(m0 >= m1 * (1 - 1e-3) or s_im[k] != 0);
        }
    }
    return d;
}

test "real aggressive early deflation: Z A Zᵀ = H, a negligible spike deflates the window" {
    inline for (.{ f64, f32 }) |F| {
        // n, ilo, ihi, nw
        for ([_][4]usize{ .{ 30, 0, 30, 4 }, .{ 60, 2, 58, 10 }, .{ 100, 0, 100, 18 }, .{ 100, 5, 95, 30 } }) |c| {
            _ = try deflateCase(F, c[0], c[1], c[2], c[3], 1);
            const d = try deflateCase(F, c[0], c[1], c[2], c[3], std.math.floatEps(F) * std.math.floatEps(F));
            try testing.expectEqual(@min(c[3], c[2] - c[1], (c[0] - 3) / 3), d.nd);
        }
    }
}
