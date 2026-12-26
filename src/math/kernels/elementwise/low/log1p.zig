//! `ln(1 + x)` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/log1p.c` with
//! `v_log1p_inline.h` (`f64`, without the `k = 0` shortcut), `la/log1pf.c`
//! with `v_log1pf_inline.h` (`f32`), over `@Vector` in place of NEON.
//! Within the source's `TEST_ULP` plus rounding: 2.45 ulp (`f64`), 1.70
//! (`f32`). `-0` stays `-0` (the source's reduction turns it into `+0`).

const std = @import("std");
const util = @import("util.zig");

const madd = util.madd;
const splat = util.splat;

/// `log1p` as `map.each` takes it.
pub fn Log1p(comptime T: type) type {
    return util.Unary(T, log1p);
}

/// `ln(1 + x)` in every lane of `x`.
pub fn log1p(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    const V = @Vector(L, T);
    const I = @Vector(L, @Int(.signed, @bitSizeOf(T)));
    const inf = std.math.inf(T);
    const y = switch (T) {
        f32 => inline32(L, x),
        f64 => inline64(L, x, false),
        else => @compileError("rstd.math.kernels.elementwise.log1pWith: f32 and f64 only"),
    };
    // not past -1 (NaN too), or past it but inf or NaN (signed, so (-1, 0)
    // stays out)
    const infnan = @as(I, @bitCast(x)) >= @as(I, @bitCast(splat(V, inf)));
    const special = @select(bool, x > splat(V, -1), infnan, splat(@Vector(L, bool), true));
    var r = @select(T, x == splat(V, 0), x, y);
    if (!util.any(special)) return r;
    r = @select(T, special, splat(V, std.math.nan(T)), r);
    r = @select(T, x == splat(V, inf), splat(V, inf), r);
    return @select(T, x == splat(V, -1), splat(V, -inf), r);
}

const f64_const = struct {
    const ln2_hi = 0x1.62e42fefa3800p-1;
    const ln2_lo = 0x1.ef35793c76730p-45;
    const hf_rt2_top = 0x3fe6a09e00000000;
    const one_m_hf_rt2_top = 0x00095f6200000000;
    const umask = 0x000fffff00000000;
    const one_top = 0x3ff;
    /// Remez, degree 20, on `[√2/2 - 1, √2 - 1]`.
    const c = [19]f64{
        -0x1.ffffffffffffbp-2, 0x1.55555555551a9p-2, -0x1.00000000008e3p-2, 0x1.9999999a32797p-3,
        -0x1.555555552fecfp-3, 0x1.249248e071e5ap-3, -0x1.ffffff8bf8482p-4, 0x1.c71c8f07da57ap-4,
        -0x1.9999ca4ccb617p-4, 0x1.7459ad2e1dfa3p-4, -0x1.554d2680a3ff2p-4, 0x1.3b4c54d487455p-4,
        -0x1.2548a9ffe80e6p-4, 0x1.0f389a24b2e07p-4, -0x1.eee4db15db335p-5, 0x1.e95b494d4a5ddp-5,
        -0x1.15fdf07cb7c73p-4, 0x1.0310b70800fcfp-4, -0x1.cfa7385bdb37ep-6,
    };
};

/// `log(1 + m)` on `[-0.25, 0.5]`, pairwise Horner.
inline fn poly64(comptime L: comptime_int, m: @Vector(L, f64), m2: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const c = f64_const.c;
    var pairs: [9]V = undefined;
    inline for (0..9) |j| pairs[j] = madd(m, splat(V, c[2 * j + 1]), splat(V, c[2 * j]));
    var p = madd(m2, splat(V, c[18]), pairs[8]);
    inline for (1..9) |j| p = madd(m2, p, pairs[8 - j]);
    return p;
}

/// The source's `log1p_inline`: no special cases; `acosh` and `atanh` share
/// it, `acosh` with the `k = 0` shortcut (`k0`): the polynomial alone near 0.
pub fn inline64(comptime L: comptime_int, x: @Vector(L, f64), comptime k0: bool) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    const m = x + splat(V, 1);
    const mi: U = @bitCast(m);
    const u = mi +% splat(U, k.one_m_hf_rt2_top);
    const ki = @as(@Vector(L, i64), @bitCast(u >> @splat(52))) - splat(@Vector(L, i64), k.one_top);
    const kf: V = @floatFromInt(ki);
    // f in [√2/2, √2) less 1
    const utop = (u & splat(U, k.umask)) +% splat(U, k.hf_rt2_top);
    const fr = @as(V, @bitCast(utop | (mi & splat(U, 0xffffffff)))) - splat(V, 1);
    // c/m, the rounding of 1 + x
    const cmr = (x - (m - splat(V, 1))) / m;
    const zero = kf == splat(V, 0);
    const f = if (k0) @select(f64, zero, x, fr) else fr;
    const cm = if (k0) @select(f64, zero, splat(V, 0), cmr) else cmr;
    const f2 = f * f;
    const p = poly64(L, f, f2);
    // k ln2 + log1p(f) + c/m
    const ylo = madd(kf, splat(V, k.ln2_lo), cm);
    const yhi = madd(kf, splat(V, k.ln2_hi), f);
    return madd(f2, p, ylo + yhi);
}

const f32_const = struct {
    const ln2 = 0x1.62e43p-1;
    const four = 0x40800000;
    const three_quarters = 0x3f400000;
    /// FPMinimax on `[-0.25, 0.5]`, past `1 - m/2`.
    const c0 = 0x1.5555aap-2;
    const c1 = -0x1.000038p-2;
    const c2 = 0x1.99675cp-3;
    const c3 = -0x1.54ef78p-3;
    const c4 = 0x1.28a1f4p-3;
    const c5 = -0x1.0da91p-3;
    const c6 = 0x1.abcb6p-4;
    const c7 = -0x1.6f0d5ep-5;
};

/// The source's `log1pf_inline`: no special cases; `asinh`, `acosh` and
/// `atanh` share it.
pub fn inline32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const I = @Vector(L, i32);
    const k = f32_const;
    // 1 + x = (1 + m) 2^e, m in [-1/4, 1/2], through s = 4 2^-e to stay normal
    const m = x + splat(V, 1);
    const e = (@as(I, @bitCast(m)) -% splat(I, k.three_quarters)) & splat(I, @as(i32, @bitCast(@as(u32, 0xff800000))));
    const eu: U = @bitCast(e);
    const s: V = @bitCast(splat(U, k.four) -% eu);
    const ms = @as(V, @bitCast(@as(U, @bitCast(x)) -% eu)) + madd(splat(V, 0.25), s, splat(V, -1));
    // log1p(m), pairwise Horner
    const q = madd(ms, splat(V, k.c0), splat(V, -0.5));
    const m2 = ms * ms;
    const p67 = madd(ms, splat(V, k.c7), splat(V, k.c6));
    const p45 = madd(ms, splat(V, k.c5), splat(V, k.c4));
    const p23 = madd(ms, splat(V, k.c3), splat(V, k.c2));
    var p = madd(m2, p67, p45);
    p = madd(m2, p, p23);
    p = madd(ms, p, splat(V, k.c1));
    p = madd(m2, m2 * p, ms);
    p = madd(m2, q, p);
    // e's unbiased exponent: float(e) 2^-23
    return madd(@as(V, @floatFromInt(e)) * splat(V, 0x1.0p-23), splat(V, k.ln2), p);
}
