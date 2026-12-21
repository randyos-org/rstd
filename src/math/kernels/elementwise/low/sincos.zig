//! `sin x` and `cos x` together as vector polynomials, ported from Arm
//! optimized-routines (commit 18338174, MIT):
//! `math/aarch64/advsimd/la/sincos.c` with `v_sincos_common.h` (`f64`) and
//! `la/sincosf.c` with `v_sincosf_common.h` (`f32`), over `@Vector` in place
//! of NEON, large arguments through `trig_reduce.zig`. Within the source's
//! `TEST_ULP` plus rounding: `sin` 3.18 ulp, `cos` 3.19 (`f64`); `sin` 1.92,
//! `cos` 1.93 (`f32`). `-0`'s `sin` stays `-0`.

const std = @import("std");
const shared = @import("../../blas/vector/util.zig");
const util = @import("util.zig");
const reduce = @import("trig_reduce.zig");

const madd = util.madd;
const splat = util.splat;

/// `sincos` as `map.each2` takes it: `.{ sin, cos }`.
pub fn SinCos(comptime T: type) type {
    return struct {
        pub fn vector(_: @This(), comptime L: comptime_int, v: @Vector(L, T)) [2]@Vector(L, T) {
            return sincos(L, T, v);
        }

        pub fn one(_: @This(), x: T) [2]T {
            const L = shared.lanes(T);
            const r = sincos(L, T, splat(@Vector(L, T), x));
            return .{ r[0][0], r[1][0] };
        }
    };
}

/// `.{ sin x, cos x }` in every lane of `x`.
pub fn sincos(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) [2]@Vector(L, T) {
    const V = @Vector(L, T);
    const r = switch (T) {
        f32 => fast32(L, x),
        f64 => fast64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.sincosWith: f32 and f64 only"),
    };
    const s = @select(T, x == splat(V, 0), x, r[0]);
    const range: T = if (T == f64) 0x1p23 else 0x1p20;
    // infinities keep the fast path's NaN
    const large = @select(bool, @abs(x) > splat(V, range), @abs(x) < splat(V, std.math.inf(T)), splat(@Vector(L, bool), false));
    if (!util.any(large)) return .{ s, r[1] };
    const sum = reduce.sum(L, T, x, false);
    return .{ @select(T, large, reduce.sinSum(L, T, sum), s), @select(T, large, reduce.cosSum(L, T, sum), r[1]) };
}

/// The integer `n` holds; 0 past the conversion's range (from large
/// arguments or NaN, which take other paths).
inline fn toInt(comptime L: comptime_int, comptime T: type, n: @Vector(L, T)) @Vector(L, @Int(.signed, @bitSizeOf(T))) {
    const bound: T = @floatFromInt(1 << (@bitSizeOf(T) - 2));
    return @intFromFloat(@select(T, @abs(n) < splat(@Vector(L, T), bound), n, splat(@Vector(L, T), 0)));
}

const f64_const = struct {
    const inv_pio4 = 0x1.45f306dc9c883p0;
    const pio4_1 = 0x1.921fb54442d18p-1;
    const pio4_2 = 0x1.1a62633145c06p-55;
    const pio4_3 = 0x1.c1cd129024e09p-108;
    const s0 = -0x1.5555555555549p-3;
    const s1 = 0x1.111111110c9fcp-7;
    const s2 = -0x1.a01a017ee4324p-13;
    const s3 = 0x1.71ddce0d4d56ap-19;
    const s4 = -0x1.ad23d835c73a6p-26;
    const c0 = -0x1.fffffffffffafp-2;
    const c1 = 0x1.5555555546cd3p-5;
    const c2 = -0x1.6c16c135e6ff1p-10;
    const c3 = 0x1.a01951408961ep-16;
    const c4 = -0x1.26e05145290c1p-22;
    /// `√2/2`, `sin(π/4)`.
    const h = 0x1.6a09e667f3bcdp-1;
};

/// `x = k π/4 + r`, `|r| ≤ π/8`, by the angle sum.
fn fast64(comptime L: comptime_int, x: @Vector(L, f64)) [2]@Vector(L, f64) {
    const V = @Vector(L, f64);
    const k = f64_const;
    const n = @round(x * splat(V, k.inv_pio4));
    const idx = toInt(L, f64, n);
    var r = madd(-n, splat(V, k.pio4_1), x);
    r = madd(-n, splat(V, k.pio4_2), r);
    r = madd(-n, splat(V, k.pio4_3), r);
    const r2 = r * r;
    const r4 = r2 * r2;
    const s14 = madd(r4, madd(r2, splat(V, k.s4), splat(V, k.s3)), madd(r2, splat(V, k.s2), splat(V, k.s1)));
    const c14 = madd(r4, madd(r2, splat(V, k.c4), splat(V, k.c3)), madd(r2, splat(V, k.c2), splat(V, k.c1)));
    var sum: reduce.Sum(L, f64) = undefined;
    sum.e = .{ .sin = madd(r, madd(r4, s14, r2 * splat(V, k.s0)), r), .cos = madd(r4, c14, r2 * splat(V, k.c0)) };
    // sin(m π/4), cos(m π/4) by m's bits, the source's table without a gather
    const I = @Vector(L, i64);
    const m = idx & splat(I, 7);
    const odd = (m & splat(I, 1)) != splat(I, 0);
    const half = (m & splat(I, 2)) != splat(I, 0);
    const sin_mag = @select(f64, odd, splat(V, k.h), @select(f64, half, splat(V, 1), splat(V, 0)));
    const cos_mag = @select(f64, odd, splat(V, k.h), @select(f64, half, splat(V, 0), splat(V, 1)));
    const sin_neg = m > splat(I, 4);
    const cos_neg = @select(bool, m >= splat(I, 3), m <= splat(I, 5), splat(@Vector(L, bool), false));
    sum.t = .{ .sin = @select(f64, sin_neg, -sin_mag, sin_mag), .cos = @select(f64, cos_neg, -cos_mag, cos_mag) };
    return .{ reduce.sinSum(L, f64, sum), reduce.cosSum(L, f64, sum) };
}

const f32_const = struct {
    const inv_pio2 = 0x1.45f306p-1;
    const pio2_1 = 0x1.921fb6p+0;
    const pio2_2 = -0x1.777a5cp-25;
    const pio2_3 = -0x1.ee59dap-50;
    /// Rounds a sum below `2^22` to the nearest integer, ties to even.
    const shift = 0x1.8p23;
    const s0 = -0x1.555546p-3;
    const s1 = 0x1.11076p-7;
    const s2 = -0x1.994eb4p-13;
    const c0 = 0x1.55554ap-5;
    const c1 = -0x1.6c0c1ap-10;
    const c2 = 0x1.99e0eep-16;
};

/// `x = n π/2 + r`, `|r| ≤ π/4`: `sin r` and `cos r`, swapped and signed by
/// `n`'s quadrant.
fn fast32(comptime L: comptime_int, x: @Vector(L, f32)) [2]@Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    const q = madd(x, splat(V, k.inv_pio2), splat(V, k.shift)) - splat(V, k.shift);
    const n: U = @bitCast(toInt(L, f32, q));
    var r = madd(-q, splat(V, k.pio2_1), x);
    r = madd(-q, splat(V, k.pio2_2), r);
    r = madd(-q, splat(V, k.pio2_3), r);
    const r2 = r * r;
    var s = madd(r2, splat(V, k.s2), splat(V, k.s1));
    s = madd(r2, s, splat(V, k.s0));
    s = madd(r * r2, s, r);
    // cos r = 1 - r²/2 + r⁴ P(r²)
    var c = madd(r2, splat(V, k.c0), splat(V, -0.5));
    c = madd(r2 * r2, madd(r2, splat(V, k.c2), splat(V, k.c1)), c);
    c = madd(c, r2, splat(V, 1));
    const swap = (n & splat(U, 1)) != splat(U, 0);
    const ss: U = @bitCast(@select(f32, swap, c, s));
    const cc: U = @bitCast(@select(f32, swap, s, c));
    const sin_sign = (n & splat(U, 2)) << @splat(30);
    const cos_sign = ((n +% splat(U, 1)) & splat(U, 2)) << @splat(30);
    return .{ @bitCast(ss ^ sin_sign), @bitCast(cc ^ cos_sign) };
}
