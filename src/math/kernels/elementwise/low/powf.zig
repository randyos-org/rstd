//! `pow`'s `f32` form, ported from Arm optimized-routines (commit 18338174,
//! MIT): `math/aarch64/advsimd/la/powf.c`, `v_powf_inline.h` and
//! `v_powrf_inline.h`, `checkint` and `zeroinfnan` of `math/powf_common.h`:
//! `exp2(y log2 |x|)` in `f64` per lane on `powf_table.zig`, the sign by
//! `y`'s parity. Lanes with a zero, infinite or NaN input take the source's
//! scalar `powf_specialcase` alone.

const std = @import("std");
const util = @import("util.zig");
const table = @import("powf_table.zig");

const madd = util.madd;
const splat = util.splat;

const k32 = struct {
    const n: f64 = 1 << table.bits;
    const off = 0x3f35d000;
    const mantissa = 0x007fffff;
    const norm = 0x1p23;
    const subnormal_bias = 23 << 23;
    /// Added to `k`, flips the result's sign once shifted into place.
    const sign_bias = 1 << (table.bits + 11);
    /// `y log2 x` (times `N`) at or under which the result is 0, past which
    /// it is infinite.
    const uflow_bound = -0x1.2cp+12;
    const oflow_bound = 0x1p+12;
    /// The rest of `y log2 x` for these sums is beyond any lane that is used.
    const clamp = 0x1p+13;
    const log2_p = [_]f64{ -0x1.6ff5daa3b3d7cp-2 * n, 0x1.ec81d03c01aebp-2 * n, -0x1.71547bb43f101p-1 * n, 0x1.7154764a815cbp0 * n };
    const exp2_p = [_]f64{ 0x1.c6af84b912394p-5 / n / n / n, 0x1.ebfce50fac4f3p-3 / n / n, 0x1.62e42ff0c52d6p-1 / n };
    /// Added and taken away, rounds to the nearest integer, ties to even.
    const shift = 0x1.8p52;
};

/// `xʸ` in every lane.
pub fn pow32(comptime L: comptime_int, x: @Vector(L, f32), y: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const ix: U = @bitCast(x);
    const iy: U = @bitCast(y);
    const special = zeroinfnan(L, ix) | zeroinfnan(L, iy);
    // the special lanes' inputs at 1, so their vector arithmetic stays defined
    const a = @select(f32, special, splat(V, 1), x);
    const b = @select(f32, special, splat(V, 1), y);
    // negative or subnormal x: the general form, else `powr`'s; positive
    // normal lanes get the same bits from either
    var out = if (util.any(a < splat(V, 0x1p-126))) negOrSmall(L, a, b) else core(L, a, b, splat(U, 0));
    if (!util.any(special)) return out;
    inline for (0..L) |i| {
        if (special[i]) out[i] = specialCase(x[i], y[i]);
    }
    return out;
}

/// Lanes of bits `i` that are a zero, an infinity or a NaN.
inline fn zeroinfnan(comptime L: comptime_int, i: @Vector(L, u32)) @Vector(L, bool) {
    const U = @Vector(L, u32);
    return ((i +% i) -% splat(U, 1)) >= splat(U, 2 * 0x7f800000 - 1);
}

/// `v_powf_x_is_neg_or_small`: `|x|ʸ`, subnormals normalized, negated for a
/// negative `x` and odd `y`, NaN for a negative `x` and `y` no integer.
fn negOrSmall(comptime L: comptime_int, x: @Vector(L, f32), y: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = k32;
    const neg = x < splat(V, 0);
    const small = @abs(x) < splat(V, 0x1p-126);
    // y/2 no integer: y odd, or no integer at all (NaN below)
    const half = y * splat(V, 0.5);
    const odd = @trunc(half) != half;
    const sign_bias = @select(u32, odd & neg, splat(U, k.sign_bias), splat(U, 0));
    var a = @abs(x);
    const norm = @as(U, @bitCast(a * splat(V, k.norm))) -% splat(U, k.subnormal_bias);
    a = @select(f32, small, @as(V, @bitCast(norm)), a);
    const r = core(L, a, y, sign_bias);
    const ok = (@trunc(y) == y) | !neg;
    return @select(f32, ok, r, splat(V, std.math.nan(f32)));
}

/// `v_powf_core`: `±exp2(y log2 x)` for positive `x`, subnormals normalized
/// as the exponent's sign, negative where `sign_bias` is set; 0 and
/// infinity past the bounds.
fn core(comptime L: comptime_int, x: @Vector(L, f32), y: @Vector(L, f32), sign_bias: @Vector(L, u32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const W = @Vector(L, f64);
    const U = @Vector(L, u32);
    const k = k32;
    const ix: U = @bitCast(x);
    // x = 2^e z, z in [off, 2 off), k = N e
    const tmp = ix -% splat(U, k.off);
    const top = tmp & ~splat(U, k.mantissa);
    const iz: V = @bitCast(ix -% top);
    const ke = @as(@Vector(L, i32), @bitCast(top)) >> @splat(23 - table.bits);
    var invc: W = undefined;
    var logc: W = undefined;
    inline for (0..L) |i| {
        const t = table.log2[@as(u5, @truncate(tmp[i] >> (23 - table.bits)))];
        invc[i] = t.invc;
        logc[i] = t.logc;
    }
    // N log2(x) = N (log1p(z/c - 1)/ln2 + log2(c) + e)
    const r = madd(@as(W, @floatCast(iz)), invc, splat(W, -1));
    const y0 = logc + @as(W, @floatFromInt(ke));
    var logx = madd(r, splat(W, k.log2_p[0]), splat(W, k.log2_p[1]));
    logx = madd(logx, r, splat(W, k.log2_p[2]));
    logx = madd(logx, r, splat(W, k.log2_p[3]));
    logx = madd(logx, r, y0);
    const ylogx = logx * @as(W, @floatCast(y));
    const p = exp2(L, @min(@max(ylogx, splat(W, -k.clamp)), splat(W, k.clamp)), sign_bias);
    // under- and overflow by `y log2 x` in `f32`
    const yl: V = @floatCast(ylogx);
    const sign = sign_bias << @splat(20 - table.bits);
    var out: V = @floatCast(p);
    out = @select(f32, yl <= splat(V, k.uflow_bound), @as(V, @bitCast(sign)), out);
    return @select(f32, yl > splat(V, k.oflow_bound), @as(V, @bitCast(sign | splat(U, 0x7f800000))), out);
}

/// `exp2_core_with_sbias`: `±2^(v/N)`, `v` within `k32.clamp`.
inline fn exp2(comptime L: comptime_int, v: @Vector(L, f64), sign_bias: @Vector(L, u32)) @Vector(L, f64) {
    const W = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = k32;
    // v = ki + r, r in [-1/2, 1/2]: kd to nearest even, ki away
    const kd = (v + splat(W, k.shift)) - splat(W, k.shift);
    const ki: U = @bitCast(@as(@Vector(L, i64), @intFromFloat(@round(v))));
    const r = v - kd;
    var t: U = undefined;
    inline for (0..L) |i| t[i] = table.exp2[@as(u5, @truncate(ki[i]))];
    const ski = ki +% @as(U, @intCast(sign_bias));
    t +%= ski << @splat(52 - table.bits);
    const s: W = @bitCast(t);
    // 2^(r/N) ~= 1 + C2 r + C1 r^2 + C0 r^3
    var p = madd(r, splat(W, k.exp2_p[0]), splat(W, k.exp2_p[1]));
    p = madd(r, p, splat(W, k.exp2_p[2]));
    return madd(p, s * r, s);
}

/// 0 for no integer, 1 for an odd one, 2 for an even one, of the bits of a
/// nonzero finite `y`.
fn checkint(iy: u32) u2 {
    const e: u32 = (iy >> 23) & 0xff;
    if (e < 0x7f) return 0;
    if (e > 0x7f + 23) return 2;
    const s: u5 = @intCast(0x7f + 23 - e);
    if ((iy & ((@as(u32, 1) << s) - 1)) != 0) return 0;
    if ((iy & (@as(u32, 1) << s)) != 0) return 1;
    return 2;
}

/// `powf_specialcase`: `xʸ` where `x` or `y` is a zero, an infinity or a NaN.
fn specialCase(x: f32, y: f32) f32 {
    const ix: u32 = @bitCast(x);
    const iy: u32 = @bitCast(y);
    if (((iy +% iy) -% 1) >= 2 * 0x7f800000 - 1) {
        if (2 *% iy == 0) return if (std.math.isSignalNan(x)) x + y else 1.0;
        if (ix == 0x3f800000) return if (std.math.isSignalNan(y)) x + y else 1.0;
        if (2 *% ix > 2 * 0x7f800000 or 2 *% iy > 2 * 0x7f800000) return x + y;
        if (2 *% ix == 2 * 0x3f800000) return 1.0;
        // |x| < 1 and y = inf, or |x| > 1 and y = -inf
        if ((2 *% ix < 2 * 0x3f800000) == ((iy & 0x80000000) == 0)) return 0.0;
        return y * y;
    }
    if (((ix +% ix) -% 1) >= 2 * 0x7f800000 - 1) {
        var x2 = x * x;
        if ((ix & 0x80000000) != 0 and checkint(iy) == 1) x2 = -x2;
        return if ((iy & 0x80000000) != 0) 1 / x2 else x2;
    }
    return x;
}
