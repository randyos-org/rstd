//! `../qz_real_deflate.zig`'s aggressive early deflation of the real QZ: the
//! equivalence, the form, the deflated eigenvalues the pencil's, and a
//! negligible spike deflating the whole window.

const std = @import("std");
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const pencil = @import("pencil.zig");
const qz_real = @import("../qz_real.zig");
const qz_real_deflate = @import("../qz_real_deflate.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;
const C = std.math.Complex(f64);

/// The eigenvalues `(α, β)` of `(a, b)`'s block `lo..hi` by the unblocked QZ.
fn eigenvalues(comptime F: type, al: std.mem.Allocator, a: Mat(F), b: Mat(F), lo: usize, hi: usize) ![][2]C {
    const k = hi - lo;
    const h = try ops.alloc(F, al, k, k);
    defer ops.free(F, al, h);
    const t = try ops.alloc(F, al, k, k);
    defer ops.free(F, al, t);
    h.copyFrom(a.sub(lo, lo, k, k));
    t.copyFrom(b.sub(lo, lo, k, k));
    const w = try al.alloc(F, 3 * k);
    defer al.free(w);
    var none = [_]F{0};
    try qz_real.hgeqzReal(check.io, F, .eigenvalues, .none, .none, k, 0, k, h.slice(), k, t.slice(), k, w[0..k], w[k .. 2 * k], w[2 * k ..], &none, 1, &none, 1);
    const out = try al.alloc([2]C, k);
    for (out, 0..) |*e, i| e.* = .{ C.init(w[i], w[k + i]), C.init(w[2 * k + i], 0) };
    return out;
}

fn deflateCase(comptime F: type, n: usize, ilo: usize, ihi: usize, nw: usize, spike: F) !qz_real_deflate.Deflation {
    const al = testing.allocator;
    var mats: [8]Mat(F) = undefined;
    for (&mats) |*m| m.* = try ops.alloc(F, al, n, n);
    defer for (mats) |m| ops.free(F, al, m);
    const a0, const b0, const a, const b, const q, const z, const qc, const zc = mats;
    check.fill(F, a0.ptr[0 .. n * n], n + nw);
    check.fill(F, b0.ptr[0 .. n * n], 5 * n + nw);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi + 1))) a0.at(i, j).* = 0;
        if (i > j) b0.at(i, j).* = 0;
    };
    const kwtop = ihi + 1 - @min(nw, ihi + 1 - ilo);
    if (kwtop > ilo) a0.at(kwtop, kwtop - 1).* *= spike;
    a.copyFrom(a0);
    b.copyFrom(b0);
    q.identity();
    z.identity();
    const w = try al.alloc(F, 3 * n);
    defer al.free(w);
    const d = try qz_real_deflate.deflate(al, check.io, F, false, ilo, ihi, nw, a, b, q, z, w[0..n], w[n .. 2 * n], w[2 * n ..], qc, zc);
    try testing.expect(d.ns + d.nd == ihi + 1 - kwtop);
    const tol = 256 * std.math.floatEps(F) * @as(F, @floatFromInt(n)) * @max(auxiliary.normMax(F, a0), auxiliary.normMax(F, b0), 1);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1) try testing.expect(@abs(a.get(i, j)) <= tol);
        if (i > j) try testing.expect(@abs(b.get(i, j)) <= tol);
    };
    try testing.expect(pencil.residual(F, n, q.slice(), a.slice(), z.slice(), a0.slice()) <= tol);
    try testing.expect(pencil.residual(F, n, q.slice(), b.slice(), z.slice(), b0.slice()) <= tol);
    // the deflated rows: split off, their eigenvalues the original block's
    if (d.nd > 0) {
        const top = ihi + 1 - d.nd;
        if (top > ilo) try testing.expect(@abs(a.get(top, top - 1)) <= tol);
        const want = try eigenvalues(F, al, a0, b0, ilo, ihi + 1);
        defer al.free(want);
        const got = try eigenvalues(F, al, a, b, top, ihi + 1);
        defer al.free(got);
        // in the chordal metric, as near-infinite eigenvalues differ hugely in the plain one
        for (got) |g| {
            var best: f64 = std.math.inf(f64);
            for (want) |e| {
                const num = g[0].mul(e[1]).sub(e[0].mul(g[1])).magnitude();
                best = @min(best, num / (std.math.hypot(g[0].magnitude(), g[1].re) * std.math.hypot(e[0].magnitude(), e[1].re)));
            }
            try testing.expect(best <= @sqrt(std.math.floatEps(F)) * 1e2);
        }
    }
    return d;
}

test "real QZ aggressive early deflation: Q (A, B) Zᵀ is the pencil, a negligible spike deflates the window" {
    inline for (.{ f64, f32 }) |F| {
        // n, ilo, ihi (inclusive), nw
        for ([_][4]usize{ .{ 20, 0, 19, 4 }, .{ 40, 2, 37, 10 }, .{ 60, 0, 59, 16 }, .{ 80, 5, 79, 21 } }) |c| {
            _ = try deflateCase(F, c[0], c[1], c[2], c[3], 1);
            const d = try deflateCase(F, c[0], c[1], c[2], c[3], std.math.floatEps(F) * std.math.floatEps(F));
            try testing.expectEqual(@min(c[3], c[2] + 1 - c[1]), d.nd);
        }
    }
}
