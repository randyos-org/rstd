//! Tests of `../../blas3/trmm/kernel.zig`'s vector diagonal block and fused tile (#719).

const std = @import("std");
const gk = @import("../../blas3/gemm/kernel.zig");
const tk = @import("../../blas3/trmm/kernel.zig");

/// Mixed magnitudes with infinities, NaNs and signed zeros sprinkled in.
pub fn fill(comptime F: type, rand: std.Random, x: []F) void {
    for (x) |*v| v.* = switch (rand.uintLessThan(u8, 16)) {
        0 => std.math.inf(F),
        1 => -std.math.inf(F),
        2 => std.math.nan(F),
        3 => -0.0,
        4 => 0.0,
        else => std.math.ldexp(rand.float(F) * 2 - 1, rand.intRangeAtMost(i32, -20, 20)),
    };
}

/// The vector diagonal block against the scalar one, bit for bit, on whole
/// tiles for every side and direction and the offsets that cut the block.
fn checkGeometry(comptime F: type, comptime geo: gk.Geometry) !void {
    const K = tk.Kernels(F, geo);
    if (comptime !K.vector_diag) return error.SkipZigTest;
    const mr: usize = K.tile_rows;
    const wn: usize = geo.nr;
    const k: usize = mr + wn + 3;
    const ld = mr + 3;
    var prng: std.Random.DefaultPrng = .init(0x719);
    const rand = prng.random();
    var pa: [k * mr]F = undefined;
    var pb: [k * wn]F = undefined;
    var c0: [ld * wn]F = undefined;
    var c1: [ld * wn]F = undefined;
    for (0..20) |_| {
        fill(F, rand, &pa);
        fill(F, rand, &pb);
        fill(F, rand, &c0);
        c1 = c0;
        const alpha: F = if (rand.boolean()) 1 else std.math.ldexp(rand.float(F) + 0.5, rand.intRangeAtMost(i32, -3, 3));
        for ([_]bool{ true, false }) |left| for ([_]bool{ true, false }) |from| {
            var o: isize = -@as(isize, @intCast(mr));
            while (o <= @as(isize, @intCast(k))) : (o += 1) {
                const width: isize = @intCast(if (left) mr else wn);
                const d0: usize = @intCast(@max(0, @min(o, @as(isize, @intCast(k)))));
                const d1: usize = @intCast(@max(0, @min(o + width, @as(isize, @intCast(k)))));
                K.diagonal(left, from, wn, d0, d1, o, &pa, &pb, &c0, ld, alpha);
                K.diagonalScalar(left, from, false, mr, wn, d0, d1, o, &pa, &pb, &c1, ld, &.{alpha});
                // a NaN's sign and payload are LLVM's to choose, which may
                // swap an add's operands: NaN for NaN, bits for the rest
                const U = if (F == f32) u32 else u64;
                for (c0, c1) |x, y| {
                    if (std.math.isNan(x) and std.math.isNan(y)) continue;
                    try std.testing.expectEqual(@as(U, @bitCast(y)), @as(U, @bitCast(x)));
                }
            }
        };
    }
}

test "trmm's vector diagonal block has the scalar loop's bits, infinities too, and its NaNs" {
    inline for (.{ f32, f64 }) |F| {
        checkGeometry(F, gk.geometry(F)) catch |e| if (e != error.SkipZigTest) return e;
        try checkGeometry(F, .{ .vl = 4, .mv = 2, .nr = 3 });
    }
}

/// `fused` against each element's kept depths summed in order, then times
/// `alpha`: depth `d` of row `t` of `op(A)` (left) or column `t` (right) is
/// kept when `d >= t` (`from`), else when `d <= t`. `C` is not read.
fn checkFused(comptime F: type, comptime geo: gk.Geometry) !void {
    const K = tk.Kernels(F, geo);
    if (comptime !K.vector_diag) return error.SkipZigTest;
    const mr: usize = K.tile_rows;
    const nr: usize = geo.nr;
    const k: usize = mr + nr + 3;
    const ld = mr + 3;
    const U = if (F == f32) u32 else u64;
    var prng: std.Random.DefaultPrng = .init(0x719f);
    const rand = prng.random();
    var pa: [k * mr]F = undefined;
    var pb: [k * nr]F = undefined;
    var c: [ld * nr]F = undefined;
    for (0..10) |_| {
        fill(F, rand, &pa);
        fill(F, rand, &pb);
        const alpha: F = if (rand.boolean()) 1 else std.math.ldexp(rand.float(F) + 0.5, rand.intRangeAtMost(i32, -3, 3));
        for (1..nr + 1) |wn| for ([_]bool{ true, false }) |left| for ([_]bool{ true, false }) |from| {
            var o: isize = -@as(isize, @intCast(mr));
            while (o <= @as(isize, @intCast(k))) : (o += 1) {
                const width: isize = @intCast(if (left) mr else wn);
                const d0: usize = @intCast(@max(0, @min(o, @as(isize, @intCast(k)))));
                const d1: usize = @intCast(@max(0, @min(o + width, @as(isize, @intCast(k)))));
                fill(F, rand, &c);
                K.fused(left, from, wn, k, d0, d1, o, &pa, &pb, &c, ld, alpha);
                for (0..wn) |j| for (0..mr) |i| {
                    const t = o + @as(isize, @intCast(if (left) i else j));
                    var s: F = 0;
                    for (0..k) |d| {
                        const di: isize = @intCast(d);
                        if (if (from) di < t else di > t) continue;
                        s = gk.madd(F, 1, pa[d * mr + i], pb[d * wn + j], s);
                    }
                    const want = alpha * s;
                    const got = c[i + j * ld];
                    if (std.math.isNan(want) and std.math.isNan(got)) continue;
                    try std.testing.expectEqual(@as(U, @bitCast(want)), @as(U, @bitCast(got)));
                };
            }
        };
    }
}

test "trmm's fused tile sums each element's kept depths in order, infinities too" {
    inline for (.{ f32, f64 }) |F| {
        checkFused(F, gk.geometry(F)) catch |e| if (e != error.SkipZigTest) return e;
        try checkFused(F, .{ .vl = 4, .mv = 2, .nr = 3 });
    }
}

/// The complex vector diagonal block against the scalar one, as
/// `checkGeometry`, conjugated or not; parts interleaved as the kernels pack
/// them.
fn checkComplex(comptime F: type, comptime geo: gk.Geometry) !void {
    const K = tk.Kernels(std.math.Complex(F), geo);
    if (comptime !K.vector_complex_diag) return error.SkipZigTest;
    const E = [2]F;
    const mr: usize = K.tile_rows;
    const wn: usize = geo.nr;
    const k: usize = mr + wn + 3;
    const ld = mr + 3;
    var prng: std.Random.DefaultPrng = .init(0x7190);
    const rand = prng.random();
    var pa: [2 * k * mr]F = undefined;
    var pb: [2 * k * wn]F = undefined;
    var c0: [2 * ld * wn]F = undefined;
    var c1: [2 * ld * wn]F = undefined;
    for (0..10) |_| {
        fill(F, rand, &pa);
        fill(F, rand, &pb);
        fill(F, rand, &c0);
        c1 = c0;
        const alpha: [2]F = if (rand.boolean()) .{ 1, 0 } else .{ rand.float(F) + 0.5, rand.float(F) - 0.5 };
        for ([_]bool{ true, false }) |left| for ([_]bool{ true, false }) |from| for ([_]bool{ true, false }) |conj| {
            var o: isize = -@as(isize, @intCast(mr));
            while (o <= @as(isize, @intCast(k))) : (o += 1) {
                const width: isize = @intCast(if (left) mr else wn);
                const d0: usize = @intCast(@max(0, @min(o, @as(isize, @intCast(k)))));
                const d1: usize = @intCast(@max(0, @min(o + width, @as(isize, @intCast(k)))));
                K.ComplexDiagonal.diagonal(left, from, conj, wn, d0, d1, o, &pa, &pb, &c0, ld, &alpha);
                const pe: [*]const E = @ptrCast(&pa);
                const be: [*]const E = @ptrCast(&pb);
                const ce: [*]E = @ptrCast(&c1);
                K.diagonalScalar(left, from, conj, mr, wn, d0, d1, o, pe, be, ce, ld, &alpha);
                const U = if (F == f32) u32 else u64;
                for (c0, c1) |x, y| {
                    if (std.math.isNan(x) and std.math.isNan(y)) continue;
                    try std.testing.expectEqual(@as(U, @bitCast(y)), @as(U, @bitCast(x)));
                }
            }
        };
    }
}

test "trmm's complex vector diagonal block has the scalar loop's bits" {
    inline for (.{ f32, f64 }) |F| {
        checkComplex(F, gk.geometry(std.math.Complex(F))) catch |e| if (e != error.SkipZigTest) return e;
        try checkComplex(F, .{ .vl = 2, .mv = 2, .nr = 3 });
    }
}
