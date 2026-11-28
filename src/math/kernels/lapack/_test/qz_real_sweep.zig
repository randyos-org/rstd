//! `../qz_real_sweep.zig`'s real multishift QZ sweep: the equivalence it
//! is, the Hessenberg-triangular form it keeps, and that it moves the
//! pencil.

const std = @import("std");
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const qz_real_sweep = @import("../qz_real_sweep.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;

/// `x y wᵀ` against `m` over `lo..hi`: the largest entry of the difference.
fn residual(comptime F: type, al: std.mem.Allocator, x: Mat(F), y: Mat(F), w: Mat(F), m: Mat(F), lo: usize, hi: usize) !F {
    const k = hi - lo;
    const t = try ops.alloc(F, al, k, k);
    defer ops.free(F, al, t);
    for (0..k) |j| for (0..k) |i| {
        var s: F = 0;
        for (0..k) |p| s += x.get(lo + i, lo + p) * y.get(lo + p, lo + j);
        t.at(i, j).* = s;
    };
    var worst: F = 0;
    for (0..k) |j| for (0..k) |i| {
        var s: F = 0;
        for (0..k) |p| s += t.get(i, p) * w.get(lo + j, lo + p);
        worst = @max(worst, @abs(s - m.get(lo + i, lo + j)));
    };
    return worst;
}

fn sweepCase(comptime F: type, n: usize, ilo: usize, ihi: usize, ns: usize, eigvals_only: bool) !void {
    const al = testing.allocator;
    var mats: [6]Mat(F) = undefined;
    for (&mats) |*m| m.* = try ops.alloc(F, al, n, n);
    defer for (mats) |m| ops.free(F, al, m);
    const a0, const b0, const a, const b, const q, const z = mats;
    check.fill(F, a0.ptr[0 .. n * n], n + ns);
    check.fill(F, b0.ptr[0 .. n * n], 3 * n + ns);
    for (0..n) |j| for (0..n) |i| {
        // Hessenberg-triangular, split at the block's edges
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi + 1))) a0.at(i, j).* = 0;
        if (i > j) b0.at(i, j).* = 0;
    };
    a.copyFrom(a0);
    b.copyFrom(b0);
    q.identity();
    z.identity();
    // shift pairs: complex conjugates and, every third, two reals
    const sh = try al.alloc(F, 3 * ns);
    defer al.free(sh);
    check.fill(F, sh, 7 + ns);
    const sr = sh[0..ns];
    const si = sh[ns .. 2 * ns];
    const ss = sh[2 * ns ..];
    var p: usize = 0;
    while (p < ns) : (p += 2) {
        sr[p + 1] = sr[p];
        si[p + 1] = -si[p];
        if (p % 6 == 4) {
            si[p] = 0;
            si[p + 1] = 0;
        }
        ss[p] = 1 + @abs(ss[p]);
        ss[p + 1] = ss[p];
    }
    const nblock = ns + 6;
    const qc = try ops.alloc(F, al, nblock, nblock);
    defer ops.free(F, al, qc);
    const zc = try ops.alloc(F, al, nblock, nblock);
    defer ops.free(F, al, zc);
    try qz_real_sweep.sweep(al, check.io, F, eigvals_only, ilo, ihi, sr, si, ss, a, b, q, z, qc, zc);
    const lo = if (eigvals_only) ilo else 0;
    const hi = if (eigvals_only) ihi + 1 else n;
    const tol = 256 * std.math.floatEps(F) * @as(F, @floatFromInt(n)) * @max(auxiliary.normMax(F, a0), auxiliary.normMax(F, b0), 1);
    for (lo..hi) |j| for (lo..hi) |i| {
        if (i > j + 1) try testing.expect(@abs(a.get(i, j)) <= tol);
        if (i > j) try testing.expect(@abs(b.get(i, j)) <= tol);
    };
    try testing.expect(try residual(F, al, q, a, z, a0, lo, hi) <= tol);
    try testing.expect(try residual(F, al, q, b, z, b0, lo, hi) <= tol);
    var moved: F = 0;
    for (lo..hi) |j| for (lo..hi) |i| {
        moved = @max(moved, @abs(a.get(i, j) - a0.get(i, j)));
    };
    try testing.expect(moved > 100 * tol);
}

test "real QZ multishift sweep: Q (A, B) Zᵀ is the pencil, Hessenberg-triangular kept" {
    inline for (.{ f64, f32 }) |F| {
        // n, ilo, ihi (inclusive), shifts
        for ([_][4]usize{ .{ 20, 0, 19, 2 }, .{ 40, 0, 39, 4 }, .{ 60, 3, 55, 8 }, .{ 100, 0, 99, 12 } }) |c| {
            for ([_]bool{ false, true }) |only| try sweepCase(F, c[0], c[1], c[2], c[3], only);
        }
    }
}
