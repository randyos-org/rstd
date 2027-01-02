//! `ASUM`: the sum of `|x|`. The portable kernels (`*_generic`)
//! and tests of every core's kernels against a plain loop.

const types = rstd.math.kernels.blas.types;
const util = @import("../../util.zig");
const Vtable = rstd.math.kernels.blas.Vtable;

const BlasLong = types.BlasLong;
const XDouble = types.XDouble;

// ---- portable kernels ------------------------------------------------------

/// `kernel/arm/asum.c` and `zasum.c`: the sum of `|x|`, of `|re| + |im|` for
/// complex; an element is `w` floats. Up to 32 bits the sum is `f64`, not
/// one running `f32` (off by 1% at 16M floats); wider than `f64`, x86_64
/// `asum.S`'s and `zasum.S`'s x87 sum (`util.extendedSum`).
fn Asum(comptime F: type, comptime w: comptime_int) type {
    return struct {
        fn k(n: BlasLong, x: [*]F, inc_x: BlasLong) callconv(types.kernelCc(F)) F {
            if (n <= 0 or inc_x <= 0) return 0;
            if (comptime types.isExtended(F)) return util.extendedSum(F, w, .abs, n, x, inc_x);
            var sum: if (@bitSizeOf(F) <= 32) f64 else F = 0;
            var i: BlasLong = 0;
            while (i < n) : (i += 1) {
                inline for (0..w) |c| sum += @abs(util.at(F, x, i * inc_x * w + c).*);
            }
            return @floatCast(sum);
        }
    };
}

pub const sasum_generic = &Asum(f32, 1).k;
pub const dasum_generic = &Asum(f64, 1).k;
pub const qasum_generic = &Asum(XDouble, 1).k;
pub const casum_generic = &Asum(f32, 2).k;
pub const zasum_generic = &Asum(f64, 2).k;
pub const xasum_generic = &Asum(XDouble, 2).k;

/// The portable kernels over `T`, any float or its `Complex`, by the slot
/// they would fill (`portable.kernel`).
pub fn Portable(comptime T: type) type {
    const F = types.Float(T);
    const w = if (types.isComplex(T)) 2 else 1;
    return struct {
        pub const asum_k = &Asum(F, w).k;
        // already `f64` for `f32`, as `.plain` wants (issue #584)
        pub const asum_wide_k = asum_k;
    };
}

/// Points every asum slot but bfloat16's at the portable kernels.
pub fn installGeneric(vt: *Vtable) void {
    vt.sasum_k = sasum_generic;
    vt.dasum_k = dasum_generic;
    vt.qasum_k = qasum_generic;
    vt.casum_k = casum_generic;
    vt.sasum_wide_k = sasum_generic;
    vt.casum_wide_k = casum_generic;
    vt.zasum_k = zasum_generic;
    vt.xasum_k = xasum_generic;
}

// ---- tests -----------------------------------------------------------------

const zigstd = rstd.zigstd;
const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const x86_64 = @import("x86_64/kernel.zig");
const power = @import("power/kernel.zig");
const check = @import("../../_test/check.zig");
const bitwise = @import("../../_test/bitwise.zig");
const reference = @import("../../_test/reference.zig");

/// `kern` against a plain loop in `f64`; `T` is the element type.
fn checkAsum(comptime T: type, kern: anytype) !void {
    const F = check.FloatOf(T);
    for (check.sizes) |n| {
        for ([_]usize{ 1, 2, 3 }) |inc| {
            var x: [check.capacity]T = undefined;
            check.fill(T, &x, n + 1);
            const W = reference.Wide(F);
            var want: W = 0;
            for (0..n) |i| {
                const v = x[i * inc];
                want += if (comptime check.isComplex(T)) @abs(@as(W, v.re)) + @abs(@as(W, v.im)) else @abs(@as(W, v));
            }
            const got = kern(@intCast(n), @as([*]F, @ptrCast(&x)), @intCast(inc));
            check.expectCloseRef(F, want, got, check.tolerance(F, 2 * n)) catch |e| return check.case(e, "asum", T, n, .{ inc, 0 });
        }
    }
}

/// 4096 thirds sum exactly in `f64`, so a wide slot that rounds once gives
/// their sum rounded once; `f32` lanes round at every add.
fn roundsOnce(vt: *const Vtable) !void {
    var x: [4096]f32 = @splat(1.0 / 3.0);
    const want: f32 = @floatCast(@as(f64, x.len) * x[0]);
    try zigstd.testExpectEqual(want, vt.sasum_wide_k.?(x.len, &x, 1));
    try zigstd.testExpectEqual(want, vt.casum_wide_k.?(x.len / 2, &x, 1));
}

fn checkAll(vt: *const Vtable) !void {
    var failed: ?anyerror = null;
    check.keep(&failed, checkAsum(f32, vt.sasum_k.?));
    check.keep(&failed, checkAsum(f64, vt.dasum_k.?));
    check.keep(&failed, checkAsum(std.math.Complex(f32), vt.casum_k.?));
    check.keep(&failed, checkAsum(std.math.Complex(f64), vt.zasum_k.?));
    // `.plain`'s own slots: as close, and rounded once (issue #584)
    check.keep(&failed, checkAsum(f32, vt.sasum_wide_k.?));
    check.keep(&failed, checkAsum(std.math.Complex(f32), vt.casum_wide_k.?));
    check.keep(&failed, roundsOnce(vt));
    if (failed) |e| return e;
}

test "portable asum kernels match a plain loop" {
    const vt = check.portableVtable();
    try checkAll(vt);
    try checkAsum(XDouble, vt.qasum_k.?);
    try checkAsum(std.math.Complex(XDouble), vt.xasum_k.?);
}

test "portable asum kernels at the extended type match a plain loop" {
    try checkAsum(check.Ext, &Asum(check.Ext, 1).k);
    try checkAsum(std.math.Complex(check.Ext), &Asum(check.Ext, 2).k);
}

test "portable f32 asum rounds once: 4096 thirds sum exactly in f64" {
    var x: [4096]f32 = @splat(1.0 / 3.0);
    const want: f32 = @floatCast(@as(f64, x.len) * x[0]);
    try zigstd.testExpectEqual(want, sasum_generic(x.len, &x, 1));
    try zigstd.testExpectEqual(want, casum_generic(x.len / 2, &x, 1));
}

test "every linked core's asum kernels match a plain loop, where this machine runs them" {
    try check.eachCore(checkAll);
}

test "the extended asum sums fold in asum.S's and zasum.S's order, bit for bit" {
    inline for (.{ f80, f128 }) |F| {
        var x: [check.capacity * 2]F = undefined;
        for (check.sizes) |n| for ([_]usize{ 1, 3 }) |inc| {
            check.fill(F, &x, n + 11);
            const len: BlasLong = @intCast(n);
            const li: BlasLong = @intCast(inc);
            inline for (.{ 1, 2 }) |w| {
                try bitwise.expectBits(F, check.plainExtendedSum(F, w, .abs, n, &x, inc), util.extendedSum(F, w, .abs, len, &x, li), "asum", n, inc);
            }
        };
    }
}

test "the extended asum sums give the values traced by hand from asum.S and zasum.S" {
    // 2^64 + 1 rounds to 2^64 in f80, so each value below depends on which
    // accumulator a term lands in and on the fold order. Traced once from
    // kernel/x86_64/: eight floats a trip by float % 4, tail floats into a0
    // (zasum: re to a0, im to a1), folded a3 + ((a2 + a0) + a1).
    const F = f80;
    const t = std.math.ldexp(@as(F, 1), 64);
    // a0 = 1, a1 = 1, a2 = t: (t + 1) + 1 = t; a tail 1 into a0 gives
    // (t + 2) + 1 = t + 4 (ties to even), into a1 it would give t + 2
    var ax = [_]F{ 1, 1, t, 0, 0, 0, 0, 0, 1 };
    try zigstd.testExpectEqual(t, util.extendedSum(F, 1, .abs, 8, &ax, 1));
    try zigstd.testExpectEqual(t + 4, util.extendedSum(F, 1, .abs, 9, &ax, 1));
    // zasum: four complex a trip; the tail's imaginary part goes to a1
    var zax = [_]F{ 1, 1, t, 0, 0, 0, 0, 0, 0, 1 };
    try zigstd.testExpectEqual(t, util.extendedSum(F, 2, .abs, 4, &zax, 1));
    try zigstd.testExpectEqual(t + 2, util.extendedSum(F, 2, .abs, 5, &zax, 1));
}

test "x86_64's Haswell and AVX-512 asum ports match a plain loop, as @Vector code on this machine" {
    if (comptime sysinfo.target.cpu.arch != .x86_64) return error.SkipZigTest;
    const P = x86_64;
    inline for (.{ false, true }) |avx512| {
        const E = P.Ported(avx512);
        try checkAsum(f32, E.entry(.sasum_k));
        try checkAsum(f64, E.entry(.dasum_k));
        if (avx512) {
            try checkAsum(std.math.Complex(f32), E.entry(.casum_k));
            try checkAsum(std.math.Complex(f64), E.entry(.zasum_k));
        }
    }
}

/// The POWER8 to 10 blocks (`power/kernel.zig`) as scalar code: float `j` of
/// a step into sum `j / l`, lane `j % l`; the sums added pairwise, the lanes
/// as `(l0 + l2) + (l1 + l3)`; then the rest in order.
fn powerModel(comptime F: type, comptime acc: usize, n: usize, x: []const F) F {
    const l = 16 / @sizeOf(F);
    const step = acc * l;
    const n1 = n - n % step;
    var a: [acc][l]F = @splat(@splat(0));
    var i: usize = 0;
    while (i < n1) : (i += step) {
        for (0..step) |j| a[j / l][j % l] += @abs(x[i + j]);
    }
    var w = acc;
    while (w > 1) : (w /= 2) {
        for (0..w / 2) |q| for (0..l) |e| {
            a[q][e] = a[2 * q][e] + a[2 * q + 1][e];
        };
    }
    var s: F = 0;
    if (n1 > 0) s = if (l == 2) a[0][0] + a[0][1] else (a[0][0] + a[0][2]) + (a[0][1] + a[0][3]);
    for (n1..n) |k| s += @abs(x[k]);
    return s;
}

test "POWER8 to 10's asum ports sum in upstream's order, bit for bit, on any machine" {
    inline for (.{ false, true }) |p10| {
        const E = power.Ported(p10);
        try checkAsum(f32, E.entry(.sasum_k));
        try checkAsum(f64, E.entry(.dasum_k));
        inline for (.{ .{ f32, .sasum_k, 8 }, .{ f64, .dasum_k, if (p10) 16 else 8 } }) |r| {
            const F = r[0];
            var x: [check.capacity]F = undefined;
            for (check.sizes) |n| {
                check.fill(F, &x, n + 5);
                try bitwise.expectBits(F, powerModel(F, r[2], n, &x), E.entry(r[1])(@intCast(n), &x, 1), "asum", n, 1);
            }
        }
    }
}

test {
    _ = @import("mips/_test/msa.zig");
    _ = @import("s390x/_test/zarch.zig");
}
