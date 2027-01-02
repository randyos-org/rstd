//! `../schur_sweep.zig`'s multishift QR sweep, real and complex: the
//! similarity it is, the Hessenberg form it keeps, and the block's outside.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const real_schur = @import("../real_schur.zig");
const complex_schur = @import("../complex_schur.zig");
const schur_sweep = @import("../schur_sweep.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;
const Float = types.Float;
const isComplex = types.isComplex;

/// `x y` into `out`, `n x n`, `y` conjugate transposed with `yh`.
fn product(comptime T: type, out: Mat(T), x: Mat(T), y: Mat(T), yh: bool) void {
    const n = out.rows;
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mul(T, x.get(i, p), if (yh) ops.conj(T, y.get(j, p)) else y.get(p, j)));
        out.at(i, j).* = s;
    };
}

fn sweepCase(comptime T: type, n: usize, ilo: usize, ihi: usize, ns: usize, want_t: bool) !void {
    const F = Float(T);
    const al = testing.allocator;
    const h0 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, h0);
    check.fill(T, h0.ptr[0 .. n * n], n + ilo + ns);
    for (0..n) |j| for (0..n) |i| {
        if (i > j + 1 or (i == j + 1 and (i == ilo or i == ihi))) h0.at(i, j).* = ops.zero(T);
    };
    // the shifts: the trailing `ns` square's eigenvalues, as the driver takes them
    const tail = try ops.alloc(T, al, ns, ns);
    defer ops.free(T, al, tail);
    tail.copyFrom(h0.sub(ihi - ns, ihi - ns, ns, ns));
    const sbuf = try al.alloc(T, 2 * ns);
    defer al.free(sbuf);
    const fbuf = try al.alloc(F, 2 * ns);
    defer al.free(fbuf);
    const s: schur_sweep.Shifts(T) = if (comptime isComplex(T)) blk: {
        _ = complex_schur.lahqr(T, false, tail, null, sbuf[0..ns], 0, ns);
        break :blk sbuf[0..ns];
    } else blk: {
        _ = real_schur.lahqr(check.io, T, false, tail, null, fbuf[0..ns], fbuf[ns..], 0, ns);
        break :blk .{ .re = fbuf[0..ns], .im = fbuf[ns..] };
    };
    const a = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, a);
    a.copyFrom(h0);
    const z = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, z);
    z.identity();
    try schur_sweep.sweep(al, check.io, T, want_t, a, z, s, ilo, ihi);
    // the workspace's trash below the subdiagonal; the block's edges still split
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        a.at(i, j).* = ops.zero(T);
    };
    if (ilo > 0) try testing.expect(ops.isZero(T, a.get(ilo, ilo - 1)));
    if (ihi < n) try testing.expect(ops.isZero(T, a.get(ihi, ihi - 1)));
    // `Z A Zᴴ = H`: the whole with `want_t`, else the block (`Z` is the
    // identity outside it)
    const lo = if (want_t) 0 else ilo;
    const hi = if (want_t) n else ihi;
    const m = hi - lo;
    const t1 = try ops.alloc(T, al, m, m);
    defer ops.free(T, al, t1);
    const t2 = try ops.alloc(T, al, m, m);
    defer ops.free(T, al, t2);
    product(T, t1, z.sub(lo, lo, m, m), a.sub(lo, lo, m, m), false);
    product(T, t2, t1, z.sub(lo, lo, m, m), true);
    const tol = 128 * std.math.floatEps(F) * @sqrt(8 * @as(F, @floatFromInt(n))) * @max(auxiliary.normMax(T, h0), 1);
    for (0..m) |j| for (0..m) |i| {
        try testing.expect(ops.abs(T, ops.sub(T, t2.get(i, j), h0.get(lo + i, lo + j))) <= tol);
    };
}

test "multishift sweep, real and complex: Z A Zᴴ = H, Hessenberg kept, the block's outside split" {
    inline for (.{ f64, f32, types.Complex64, types.Complex32 }) |T| {
        // n, ilo, ihi, shifts
        for ([_][4]usize{ .{ 12, 0, 12, 2 }, .{ 30, 0, 30, 4 }, .{ 60, 3, 55, 8 }, .{ 100, 0, 100, 12 }, .{ 100, 10, 90, 16 } }) |c| {
            for ([_]bool{ true, false }) |want_t| try sweepCase(T, c[0], c[1], c[2], c[3], want_t);
        }
    }
}
