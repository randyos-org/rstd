//! Tests of `../../blas3/trmm/`'s vector diagonal blocks and fused tiles (#719).

const std = @import("std");
const bitwise = @import("../bitwise.zig");
const gk = @import("../../blas3/gemm/kernel/__root__.zig");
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
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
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
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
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
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ f32, f64 }) |F| {
        checkComplex(F, gk.geometry(std.math.Complex(F))) catch |e| if (e != error.SkipZigTest) return e;
        try checkComplex(F, .{ .vl = 2, .mv = 2, .nr = 3 });
    }
}

/// `ComplexFused.fused` against each element's kept depths stepped in order
/// as a lane of `contractedTile` steps, then times `alpha`. `C` is not read.
fn checkComplexFused(comptime F: type, comptime geo: gk.Geometry) !void {
    const K = tk.Kernels(std.math.Complex(F), geo);
    if (comptime !K.vector_complex_fused or !geo.contracted) return error.SkipZigTest;
    const mr: usize = K.tile_rows;
    const nr: usize = geo.nr;
    const k: usize = mr + nr + 3;
    const ld = mr + 3;
    const U = if (F == f32) u32 else u64;
    var prng: std.Random.DefaultPrng = .init(0x719c);
    const rand = prng.random();
    var pa: [2 * k * mr]F = undefined;
    var pb: [2 * k * nr]F = undefined;
    var c: [2 * ld * nr]F = undefined;
    for (0..5) |_| {
        fill(F, rand, &pa);
        fill(F, rand, &pb);
        const alpha: [2]F = if (rand.boolean()) .{ 1, 0 } else .{ rand.float(F) + 0.5, rand.float(F) - 0.5 };
        for (1..nr + 1) |wn| for ([_]bool{ true, false }) |left| for ([_]bool{ true, false }) |from| for ([_]bool{ true, false }) |conj| {
            // the gemm tile's conjugation, and the signs its sums take
            const cj: gk.Conj = if (!conj) .n else if (left) .l else .r;
            const same = cj.ofA() == cj.ofB();
            const sr: F = if (cj == .n or cj == .b) -1 else 1;
            const si: F = if (cj == .r or cj == .b) -1 else 1;
            var o: isize = -@as(isize, @intCast(mr));
            while (o <= @as(isize, @intCast(k))) : (o += 1) {
                const width: isize = @intCast(if (left) mr else wn);
                const d0: usize = @intCast(@max(0, @min(o, @as(isize, @intCast(k)))));
                const d1: usize = @intCast(@max(0, @min(o + width, @as(isize, @intCast(k)))));
                fill(F, rand, &c);
                K.ComplexFused.fused(left, from, conj, wn, k, d0, d1, o, &pa, &pb, &c, ld, &alpha);
                for (0..wn) |j| for (0..mr) |i| {
                    const t = o + @as(isize, @intCast(if (left) i else j));
                    var re: F = 0;
                    var im: F = 0;
                    for (0..k) |d| {
                        const di: isize = @intCast(d);
                        if (if (from) di < t else di > t) continue;
                        const x = pa[2 * (d * mr + i) ..][0..2];
                        const y = pb[2 * (d * wn + j) ..][0..2];
                        re = addSub(F, same, true, x[0], y[0], re);
                        im = addSub(F, same, false, x[1], y[0], im);
                        re = addSub(F, same, true, x[1], y[1], re);
                        im = addSub(F, same, false, x[0], y[1], im);
                    }
                    re *= sr;
                    im *= si;
                    const want = [2]F{ gk.madd(F, 1, re, alpha[0], im * -alpha[1]), gk.madd(F, 1, im, alpha[0], re * alpha[1]) };
                    for (want, c[2 * (i + j * ld) ..][0..2]) |w, g| {
                        if (std.math.isNan(w) and std.math.isNan(g)) continue;
                        try std.testing.expectEqual(@as(U, @bitCast(w)), @as(U, @bitCast(g)));
                    }
                };
            }
        };
    }
}

/// One lane of the gemm tile's `addSub`: `a b - c` in a real lane where
/// `same` and in an imaginary one where not, else `a b + c`. `c` passes
/// through a volatile load: aarch64 LLVM turns `-c` of an FMA's result into
/// `fnmadd`, flipping an exact zero's sign (issue #1433).
fn addSub(comptime F: type, same: bool, real: bool, a: F, b: F, c: F) F {
    var held = c;
    const v = @as(*volatile F, &held).*;
    return @mulAdd(F, a, b, if (same == real) -v else v);
}

test "trmm's fused complex tile steps each element's kept depths as the gemm tile does" {
    inline for (.{ f32, f64 }) |F| {
        checkComplexFused(F, gk.geometry(std.math.Complex(F))) catch |e| if (e != error.SkipZigTest) return e;
        try checkComplexFused(F, .{ .vl = 2, .mv = 2, .nr = 3, .contracted = true });
    }
}

/// `ComplexFused.fused` on vectors of whole elements against each element's
/// kept depths summed as a lane of `vectorTile` sums them (A's parts times
/// B's real part, and times its imaginary part), then signed, times `alpha`.
fn checkComplexVectorFused(comptime F: type, comptime geo: gk.Geometry) !void {
    const K = tk.Kernels(std.math.Complex(F), geo);
    if (comptime !K.vector_complex_fused or geo.contracted) return error.SkipZigTest;
    const mr: usize = K.tile_rows;
    const nr: usize = geo.nr;
    const k: usize = mr + nr + 3;
    const ld = mr + 3;
    const U = if (F == f32) u32 else u64;
    var prng: std.Random.DefaultPrng = .init(0x1450);
    const rand = prng.random();
    var pa: [2 * k * mr]F = undefined;
    var pb: [2 * k * nr]F = undefined;
    var c: [2 * ld * nr]F = undefined;
    for (0..5) |_| {
        fill(F, rand, &pa);
        fill(F, rand, &pb);
        const alpha: [2]F = if (rand.boolean()) .{ 1, 0 } else .{ rand.float(F) + 0.5, rand.float(F) - 0.5 };
        for (1..nr + 1) |wn| for ([_]bool{ true, false }) |left| for ([_]bool{ true, false }) |from| for ([_]bool{ true, false }) |conj| {
            // the gemm tile's conjugation, and the signs it gives the sums
            const cj: gk.Conj = if (!conj) .n else if (left) .l else .r;
            const sr: F = if (cj == .n or cj == .b) -1 else 1;
            const si: F = if (cj == .r or cj == .b) -1 else 1;
            const ya: F = if (cj.ofA()) -1 else 1;
            var o: isize = -@as(isize, @intCast(mr));
            while (o <= @as(isize, @intCast(k))) : (o += 1) {
                const width: isize = @intCast(if (left) mr else wn);
                const d0: usize = @intCast(@max(0, @min(o, @as(isize, @intCast(k)))));
                const d1: usize = @intCast(@max(0, @min(o + width, @as(isize, @intCast(k)))));
                fill(F, rand, &c);
                K.ComplexFused.fused(left, from, conj, wn, k, d0, d1, o, &pa, &pb, &c, ld, &alpha);
                for (0..wn) |j| for (0..mr) |i| {
                    const t = o + @as(isize, @intCast(if (left) i else j));
                    // xu, yu, xv, yv
                    var s: [4]F = @splat(0);
                    for (0..k) |d| {
                        const di: isize = @intCast(d);
                        if (if (from) di < t else di > t) continue;
                        const x = pa[2 * (d * mr + i) ..][0..2];
                        const y = pb[2 * (d * wn + j) ..][0..2];
                        s = .{ gk.madd(F, 1, x[0], y[0], s[0]), gk.madd(F, 1, x[1], y[0], s[1]), gk.madd(F, 1, x[0], y[1], s[2]), gk.madd(F, 1, x[1], y[1], s[3]) };
                    }
                    const re = gk.madd(F, 1, s[3], sr, s[0]);
                    const im = gk.madd(F, 1, s[2], si, s[1] * ya);
                    const want = [2]F{ gk.madd(F, 1, re, alpha[0], im * -alpha[1]), gk.madd(F, 1, im, alpha[0], re * alpha[1]) };
                    for (want, c[2 * (i + j * ld) ..][0..2]) |w, g| {
                        if (std.math.isNan(w) and std.math.isNan(g)) continue;
                        try std.testing.expectEqual(@as(U, @bitCast(w)), @as(U, @bitCast(g)));
                    }
                };
            }
        };
    }
}

test "trmm's fused complex tile on whole elements sums each element's kept depths as the gemm tile does" {
    inline for (.{ f32, f64 }) |F| {
        checkComplexVectorFused(F, gk.geometry(std.math.Complex(F))) catch |e| if (e != error.SkipZigTest) return e;
        try checkComplexVectorFused(F, .{ .vl = 2, .mv = 2, .nr = 3 });
    }
}
