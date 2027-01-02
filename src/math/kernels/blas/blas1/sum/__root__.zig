//! `SUM`: the sum of `x` (`re + im` for complex). The portable kernels
//! (`*_generic`) and tests of every core's kernels against a plain loop.

const sysinfo = @import("builtin");
const blas = rstd.math.kernels.blas;
const types = rstd.math.kernels.blas.types;
const util = @import("../../util.zig");
const Vtable = rstd.math.kernels.blas.Vtable;

const BlasLong = types.BlasLong;
const XDouble = types.XDouble;

// ---- portable kernels ------------------------------------------------------

/// `kernel/arm/sum.c` and `zsum.c`: the sum of `x`, of `re + im` for complex
/// (unlike `asum`, no absolute value); an element is `w` floats. Up to 32
/// bits the sum is `f64`, as in `asum`. `sum.c`'s plain loop: its unit-stride
/// vectors (`kernel/simd/intrin.h`) are `vector.zig`'s `sum` where a core
/// takes it (`x86_64/kernel.zig`).
fn Sum(comptime F: type, comptime w: comptime_int) type {
    return struct {
        fn k(n: BlasLong, x: [*]F, inc_x: BlasLong) callconv(types.kernelCc(F)) F {
            if (n <= 0 or inc_x <= 0) return 0;
            var sum: if (@bitSizeOf(F) <= 32) f64 else F = 0;
            var i: BlasLong = 0;
            while (i < n) : (i += 1) {
                inline for (0..w) |c| sum += util.at(F, x, i * inc_x * w + c).*;
            }
            return @floatCast(sum);
        }
    };
}

pub const ssum_generic = &Sum(f32, 1).k;
pub const dsum_generic = &Sum(f64, 1).k;
pub const qsum_generic = &Sum(XDouble, 1).k;
pub const csum_generic = &Sum(f32, 2).k;
pub const zsum_generic = &Sum(f64, 2).k;
pub const xsum_generic = &Sum(XDouble, 2).k;

/// The portable kernels over `T`, any float or its `Complex`, by the slot
/// they would fill (`portable.kernel`).
pub fn Portable(comptime T: type) type {
    const F = types.Float(T);
    const w = if (types.isComplex(T)) 2 else 1;
    return struct {
        pub const sum_k = &Sum(F, w).k;
        // already `f64` for `f32`, as `.plain` wants (issue #584)
        pub const sum_wide_k = sum_k;
    };
}

/// Points every sum slot but bfloat16's at the portable kernels.
pub fn installGeneric(vt: *Vtable) void {
    vt.ssum_k = ssum_generic;
    vt.dsum_k = dsum_generic;
    vt.qsum_k = qsum_generic;
    vt.csum_k = csum_generic;
    vt.ssum_wide_k = ssum_generic;
    vt.csum_wide_k = csum_generic;
    vt.zsum_k = zsum_generic;
    vt.xsum_k = xsum_generic;
}

// ---- tests -----------------------------------------------------------------

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../_test/check.zig");
const bitwise = @import("../../_test/bitwise.zig");
const reference = @import("../../_test/reference.zig");

/// `kern` against a plain loop in `f64`; `T` is the element type.
fn checkSum(comptime T: type, kern: anytype) !void {
    const F = check.FloatOf(T);
    const complex = comptime check.isComplex(T);
    for (check.sizes) |n| {
        for ([_]usize{ 1, 2, 3 }) |inc| {
            var x: [check.capacity]T = undefined;
            check.fill(T, &x, n + 1);
            const W = reference.Wide(F);
            var acc: W = 0;
            for (0..n) |i| {
                const v = x[i * inc];
                acc += if (comptime complex) @as(W, v.re) + @as(W, v.im) else @as(W, v);
            }
            const want = acc;
            const got = kern(@intCast(n), @as([*]F, @ptrCast(&x)), @intCast(inc));
            check.expectCloseRef(F, want, got, check.tolerance(F, 2 * n)) catch |e| return check.case(e, "sum", T, n, .{ inc, 0 });
        }
    }
}

/// 4096 thirds sum exactly in `f64`, so a wide slot that rounds once gives
/// their sum rounded once; `f32` lanes round at every add.
fn roundsOnce(vt: *const Vtable) !void {
    var x: [4096]f32 = @splat(1.0 / 3.0);
    const want: f32 = @floatCast(@as(f64, x.len) * x[0]);
    try std.testing.expectEqual(want, vt.ssum_wide_k.?(x.len, &x, 1));
    try std.testing.expectEqual(want, vt.csum_wide_k.?(x.len / 2, &x, 1));
}

fn checkAll(vt: *const Vtable) !void {
    var failed: ?anyerror = null;
    check.keep(&failed, checkSum(f32, vt.ssum_k.?));
    check.keep(&failed, checkSum(f64, vt.dsum_k.?));
    check.keep(&failed, checkSum(std.math.Complex(f32), vt.csum_k.?));
    check.keep(&failed, checkSum(std.math.Complex(f64), vt.zsum_k.?));
    // `.plain`'s own slots: as close, and rounded once (issue #584)
    check.keep(&failed, checkSum(f32, vt.ssum_wide_k.?));
    check.keep(&failed, checkSum(std.math.Complex(f32), vt.csum_wide_k.?));
    check.keep(&failed, roundsOnce(vt));
    if (failed) |e| return e;
}

test "portable sum kernels match a plain loop" {
    const vt = check.portableVtable();
    try checkAll(vt);
    try checkSum(XDouble, vt.qsum_k.?);
    try checkSum(std.math.Complex(XDouble), vt.xsum_k.?);
}

test "portable sum kernels at the extended type match a plain loop" {
    try checkSum(check.Ext, &Sum(check.Ext, 1).k);
    try checkSum(std.math.Complex(check.Ext), &Sum(check.Ext, 2).k);
}

test "every linked core's sum kernels match a plain loop, where this machine runs them" {
    try check.eachCore(checkAll);
}

/// No `s`, `d`, `c` or `z` sum slot of `vt` holds the portable loop.
fn checkTuned(vt: *const Vtable) !void {
    const portable = check.portableVtable();
    inline for ([_]util.Slot{ .ssum_k, .dsum_k, .csum_k, .zsum_k }) |slot| {
        try std.testing.expect(@field(vt, @tagName(slot)).? != @field(portable, @tagName(slot)).?);
    }
}

test "no linked x86_64 core sums in the portable loop, nor an arm64 one on Apple's systems" {
    // T192: `kernel/arm/sum.c` is vectors upstream, and Accelerate has no `sum`
    const arch = sysinfo.target.cpu.arch;
    if (comptime !(arch == .x86_64 or (arch == .aarch64 and sysinfo.target.os.tag.isDarwin()))) return error.SkipZigTest;
    try check.eachCore(checkTuned);
}

/// `vector.zig`'s `f32`-lane unit-stride `sum` (`.fast`, issue #584) written
/// out plainly, `blas1/fast.zig`'s order: two sums of `W` floats a step, a
/// last `W` into the first, native vectors (`L`) into a third; the first two
/// added and halved to `L` lanes, the third added, halved to one, then the
/// rest in order.
fn laneOrder(comptime F: type, len: usize, x: []const F) F {
    const W = blas.vector.Real(F, 4).W;
    const L = blas.vector.lanes(F);
    var acc: [2][W]F = @splat(@splat(0));
    var i: usize = 0;
    while (i + 2 * W <= len) : (i += 2 * W) for (0..2) |q| for (0..W) |k| {
        acc[q][k] += x[i + q * W + k];
    };
    if (i + W <= len) {
        for (0..W) |k| acc[0][k] += x[i + k];
        i += W;
    }
    var t: [L]F = @splat(0);
    while (i + L <= len) : (i += L) for (0..L) |k| {
        t[k] += x[i + k];
    };
    var v: [W]F = undefined;
    for (0..W) |k| v[k] = acc[0][k] + acc[1][k];
    var m: usize = W;
    while (m > L) : (m /= 2) for (0..m / 2) |k| {
        v[k] += v[k + m / 2];
    };
    for (0..L) |k| v[k] += t[k];
    m = L;
    while (m > 1) : (m /= 2) for (0..m / 2) |k| {
        v[k] += v[k + m / 2];
    };
    var s = v[0];
    while (i < len) : (i += 1) s += x[i];
    return s;
}

/// `vector.zig`'s `sum` order written out plainly over the `w * n` floats
/// (`w` 2 for complex), summed in `D`: unit stride, float `i` of each full `2 * W` into
/// lane `i % W` of sum `i / W % 2`, `W` the accumulators' width (`AW` for `f64` sums of `f32`, the
/// vector's for `F`'s own: issue #584); strided, element `i` of each full group into lane `i % 4`
/// (real), or into sum `i % 2` by parts (complex). Then the sums lane by lane, at unit stride halved
/// to one lane, strided the lanes in order, and the rest in order.
fn vectorOrder(comptime F: type, comptime D: type, comptime w: comptime_int, n: usize, x: []const F, inc: usize) F {
    const R = blas.vector.Real(F, 4);
    if (inc == 1 and D != R.D) return laneOrder(F, w * n, x);
    const W = if (D == R.D) R.AW else R.W;
    if (inc == 1) {
        const len = w * n;
        var acc: [2][W]D = @splat(@splat(0));
        var i: usize = 0;
        while (i + 2 * W <= len) : (i += 2 * W) for (0..2) |q| for (0..W) |k| {
            acc[q][k] += x[i + q * W + k];
        };
        // the two lane by lane, then halved to one lane (issue #594)
        var v: [W]D = undefined;
        for (0..W) |k| v[k] = acc[0][k] + acc[1][k];
        var m: usize = W;
        while (m > 1) : (m /= 2) for (0..m / 2) |k| {
            v[k] += v[k + m / 2];
        };
        var s = v[0];
        while (i < len) : (i += 1) s += x[i];
        return @floatCast(s);
    }
    if (w == 1) {
        var acc: [4]D = @splat(0);
        var i: usize = 0;
        while (i + 4 <= n) : (i += 4) for (0..4) |k| {
            acc[k] += x[(i + k) * inc];
        };
        var s: D = acc[0];
        for (1..4) |k| s += acc[k];
        while (i < n) : (i += 1) s += x[i * inc];
        return @floatCast(s);
    }
    // four sums an element at a time, the tail into the first (issue #724)
    var acc: [4][2]D = @splat(@splat(0));
    const body = n / 4 * 4;
    for (0..n) |i| for (0..2) |c| {
        acc[if (i < body) i % 4 else 0][c] += x[2 * i * inc + c];
    };
    var v: [2]D = undefined;
    for (0..2) |c| v[c] = (acc[0][c] + acc[1][c]) + (acc[2][c] + acc[3][c]);
    return @floatCast(v[0] + v[1]);
}

fn checkVectorSum(comptime F: type, comptime w: comptime_int) !void {
    const K = if (w == 2) blas.vector.Complex(F, 4) else blas.vector.Real(F, 4);
    const nan = std.math.nan(F);
    const inf = std.math.inf(F);
    const tiny = std.math.floatTrueMin(F);
    const specials = [_][2]F{ .{ nan, 1 }, .{ inf, 1 }, .{ inf, -inf }, .{ tiny, -tiny }, .{ tiny, 3 * tiny }, .{ std.math.floatMax(F), std.math.floatMax(F) } };
    var x: [w * check.capacity]F = undefined;
    for ([_]usize{ 0, 1, 2, 3, 7, 8, 15, 16, 17, 31, 32, 33, 65, 100, 257 }) |n| {
        for (0..specials.len + 2) |p| for ([_]usize{ 1, 2, 3 }) |inc| {
            var prng = std.Random.DefaultPrng.init(n * 31 + p);
            const r = prng.random();
            // magnitudes over many binades, so the order shows in the bits;
            // past `specials`, all denormals, then none
            for (&x) |*v| v.* = if (p == specials.len) tiny * @as(F, @floatFromInt(r.intRangeAtMost(i32, -99, 99))) else (r.float(F) - 0.5) * std.math.ldexp(@as(F, 1), r.intRangeAtMost(i32, -20, 20));
            if (p < specials.len and n > 0) for (specials[p]) |v| {
                x[w * inc * r.uintLessThan(usize, n) + r.uintLessThan(usize, w)] = v;
            };
            // `sum` in `F`'s lanes (`.fast`), and `sum_wide` in `f64` for `f32` (`.plain`)
            const want = vectorOrder(F, F, w, n, &x, inc);
            const got = K.sum(@intCast(n), &x, @intCast(inc));
            if (!(std.math.isNan(want) and std.math.isNan(got))) try bitwise.expectBits(F, want, got, if (w == 2) "vector sum, complex" else "vector sum", n, inc);
            if (F == f32) {
                const want_w = vectorOrder(F, f64, w, n, &x, inc);
                const got_w = K.sum_wide(@intCast(n), &x, @intCast(inc));
                if (!(std.math.isNan(want_w) and std.math.isNan(got_w))) try bitwise.expectBits(F, want_w, got_w, if (w == 2) "vector sum_wide, complex" else "vector sum_wide", n, inc);
            }
            // a negative or zero stride sums nothing, as the portable kernels
            for ([_]BlasLong{ 0, -1, -2 }) |neg| try std.testing.expectEqual(@as(F, 0), K.sum(@intCast(n), &x, neg));
        };
    }
}

test "the @Vector sum kernels add in their stated order, bit for bit, special values and denormals too" {
    // not where lanes flush, which no core's kernels use, nor on the x87,
    // whose bits hang on spills
    inline for (.{ f32, f64 }) |F| {
        if (comptime util.vectorIeee(F) and !util.onX87(f64)) inline for (.{ 1, 2 }) |w| try checkVectorSum(F, w);
    }
}

test "the @Vector f32 sum_wide rounds once: 4096 thirds sum exactly in f64" {
    if (comptime !util.vectorIeee(f32)) return;
    var x: [4096]f32 = @splat(1.0 / 3.0);
    const want: f32 = @floatCast(@as(f64, x.len) * x[0]);
    try std.testing.expectEqual(want, blas.vector.Real(f32, 4).sum_wide(x.len, &x, 1));
    try std.testing.expectEqual(want, blas.vector.Complex(f32, 4).sum_wide(x.len / 2, &x, 1));
}
