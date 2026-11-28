//! `../real_sweep.zig`'s multishift QR sweep: the similarity it is, the
//! Hessenberg form it keeps, and the block's outside.

const std = @import("std");
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const real_schur = @import("../real_schur.zig");
const real_sweep = @import("../real_sweep.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;

/// `x y` into `out`, `n x n`, `y` transposed with `yt`.
fn product(comptime F: type, out: Mat(F), x: Mat(F), y: Mat(F), yt: bool) void {
    const n = out.rows;
    for (0..n) |j| for (0..n) |i| {
        var s: F = 0;
        for (0..n) |p| s += x.get(i, p) * (if (yt) y.get(j, p) else y.get(p, j));
        out.at(i, j).* = s;
    };
}

fn sweepCase(comptime F: type, n: usize, ilo: usize, ihi: usize, ns: usize, want_t: bool) !void {
    const al = testing.allocator;
    const h0 = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, h0);
    check.fill(F, h0.ptr[0 .. n * n], n + ilo + ns);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi))) h0.at(i, j).* = 0;
    };
    // the shifts: the trailing `ns` square's eigenvalues, as the driver takes them
    const tail = try ops.alloc(F, al, ns, ns);
    defer ops.free(F, al, tail);
    tail.copyFrom(h0.sub(ihi - ns, ihi - ns, ns, ns));
    const s_re = try al.alloc(F, ns);
    defer al.free(s_re);
    const s_im = try al.alloc(F, ns);
    defer al.free(s_im);
    _ = real_schur.lahqr(check.io, F, false, tail, null, s_re, s_im, 0, ns);
    const a = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, a);
    a.copyFrom(h0);
    const z = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, z);
    z.identity();
    try real_sweep.sweep(al, check.io, F, want_t, a, z, s_re, s_im, ilo, ihi);
    // the workspace's trash below the subdiagonal; the block's edges still split
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        a.at(i, j).* = 0;
    };
    if (ilo > 0) try testing.expectEqual(@as(F, 0), a.get(ilo, ilo - 1));
    if (ihi < n) try testing.expectEqual(@as(F, 0), a.get(ihi, ihi - 1));
    // `Z A Zᵀ = H`: the whole with `want_t`, else the block (`Z` is the
    // identity outside it)
    const lo = if (want_t) 0 else ilo;
    const hi = if (want_t) n else ihi;
    const m = hi - lo;
    const t1 = try ops.alloc(F, al, m, m);
    defer ops.free(F, al, t1);
    const t2 = try ops.alloc(F, al, m, m);
    defer ops.free(F, al, t2);
    product(F, t1, z.sub(lo, lo, m, m), a.sub(lo, lo, m, m), false);
    product(F, t2, t1, z.sub(lo, lo, m, m), true);
    const tol = 128 * std.math.floatEps(F) * @sqrt(8 * @as(F, @floatFromInt(n))) * @max(auxiliary.normMax(F, h0), 1);
    for (0..m) |j| for (0..m) |i| {
        try testing.expect(@abs(t2.get(i, j) - h0.get(lo + i, lo + j)) <= tol);
    };
}

test "real multishift sweep: Z A Zᵀ = H, Hessenberg kept, the block's outside split" {
    inline for (.{ f64, f32 }) |F| {
        // n, ilo, ihi, shifts
        for ([_][4]usize{ .{ 12, 0, 12, 2 }, .{ 30, 0, 30, 4 }, .{ 60, 3, 55, 8 }, .{ 100, 0, 100, 12 }, .{ 100, 10, 90, 16 } }) |c| {
            for ([_]bool{ true, false }) |want_t| try sweepCase(F, c[0], c[1], c[2], c[3], want_t);
        }
    }
}
