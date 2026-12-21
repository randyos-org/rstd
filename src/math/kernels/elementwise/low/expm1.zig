//! `eˣ − 1` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/expm1.c` (`f64`) and
//! `la/expm1f.c` (`f32`), over `@Vector` in place of NEON. Within the
//! source's `TEST_ULP` plus rounding: 2.06 ulp (`f64`), 1.63 (`f32`). Each
//! lane takes the special case alone, and `-0` stays `-0` (the source's
//! reduction turns it into `+0`).

const util = @import("util.zig");
const exp_special = @import("exp_special.zig");

const madd = util.madd;
const splat = util.splat;

/// `expm1` as `map.each` takes it.
pub fn Expm1(comptime T: type) type {
    return util.Unary(T, expm1);
}

/// `eˣ − 1` in every lane of `x`.
pub fn expm1(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    const y = switch (T) {
        f32 => expm1f32(L, x),
        f64 => expm1f64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.expm1With: f32 and f64 only"),
    };
    return @select(T, x == splat(@Vector(L, T), 0), x, y);
}

const f64_const = struct {
    /// `|x|` past which the scale overflows: `ln(√2 2^1023)`.
    const special_bound = 0x1.62b7d369a5aa9p+9;
    /// `n` past which it overflows even split.
    const scale_bound = 0x1.4p+10;
    const inv_ln2 = 0x1.71547652b82fep0;
    const ln2_hi = 0x1.62e42fefa39efp-1;
    const ln2_lo = 0x1.abc9e3b39803fp-56;
    const exponent_bias = 0x3ff0000000000000;
    const c1 = 0x1.5555555555559p-3;
    const c2 = 0x1.555555555554bp-5;
    const c3 = 0x1.111111110f663p-7;
    const c4 = 0x1.6c16c16c1b5f3p-10;
    const c5 = 0x1.a01a01affa35dp-13;
    const c6 = 0x1.a01a018b4ecbbp-16;
    const c7 = 0x1.71ddf82db5bb4p-19;
    const c8 = 0x1.27e517fc0d54bp-22;
    const c9 = 0x1.af5eedae67435p-26;
    const c10 = 0x1.1f143d060a28ap-29;
};

/// `x = n ln2 + f`: `n`, `2^n`, `expm1(f)` and (`f32`) `n`'s exponent bits.
fn Parts(comptime L: comptime_int, comptime T: type) type {
    const V = @Vector(L, T);
    return struct { n: V, scale: V, poly: V, e: @Vector(L, @Int(.unsigned, @bitSizeOf(T))) };
}

/// `eˣ − 1` for `|x|` below the special bound: the sources' `expm1_inline`
/// and `expm1f_inline`, which `sinh` and `tanh` share.
pub inline fn fast(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    const a = if (T == f32) parts32(L, x) else parts64(L, x);
    return madd(a.poly, a.scale, a.scale - splat(@Vector(L, T), 1));
}

fn expm1f64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const k = f64_const;
    const a = parts64(L, x);
    const y = madd(a.poly, a.scale, a.scale - splat(V, 1));
    const special = @abs(x) >= splat(V, k.special_bound);
    if (!util.any(special)) return y;
    return @select(f64, special, exp_special.special64(L, a.poly, a.n, a.scale, k.scale_bound) - splat(V, 1), y);
}

inline fn parts64(comptime L: comptime_int, x: @Vector(L, f64)) Parts(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    // n = round(x / ln2), f = x - n ln2 in [-ln2/2, ln2/2]
    const n = @round(x * splat(V, k.inv_ln2));
    var f = madd(-n, splat(V, k.ln2_hi), x);
    f = madd(-n, splat(V, k.ln2_lo), f);
    // expm1(f) ~ f + f^2 P(f)
    const f2 = f * f;
    const f4 = f2 * f2;
    const p01 = madd(f, splat(V, k.c1), splat(V, 0.5));
    const p23 = madd(f, splat(V, k.c3), splat(V, k.c2));
    const p45 = madd(f, splat(V, k.c5), splat(V, k.c4));
    const p67 = madd(f, splat(V, k.c7), splat(V, k.c6));
    const p03 = madd(f2, p23, p01);
    const p47 = madd(f2, p67, p45);
    const p89 = madd(f, splat(V, k.c9), splat(V, k.c8));
    var poly = madd(f2, splat(V, k.c10), p89);
    poly = madd(f4, poly, p47);
    poly = madd(f4, poly, p03);
    poly = madd(f2, poly, f);
    // scale = 2^n; lanes past the scale bound or NaN (NEON's conversion
    // saturates) take the split below or stay NaN
    const ni: @Vector(L, i64) = @intFromFloat(@select(f64, @abs(n) <= splat(V, k.scale_bound), n, splat(V, 0)));
    const e = @as(U, @bitCast(ni)) << @splat(52);
    const scale: V = @bitCast(e +% splat(U, k.exponent_bias));
    return .{ .n = n, .scale = scale, .poly = poly, .e = e };
}

const f32_const = struct {
    /// `|x|` past which the scale overflows, about 88.38.
    const special_bound = 0x1.4d814bbe4473dp+6;
    /// `|n|` past which even the split overflows (`exp_special.special32`).
    const scale_bound = 0x1.8p+7;
    const inv_ln2 = 0x1.715476p+0;
    const ln2_hi = 0x1.62e4p-1;
    const ln2_lo = 0x1.7f7d1cp-20;
    const exponent_bias = 0x3f800000;
    const c0 = 0x1.fffffep-2;
    const c1 = 0x1.5554aep-3;
    const c2 = 0x1.555736p-5;
    const c3 = 0x1.12287cp-7;
    const c4 = 0x1.6b55a2p-10;
};

fn expm1f32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const k = f32_const;
    const a = parts32(L, x);
    const y = madd(a.poly, a.scale, a.scale - splat(V, 1));
    const special = @abs(x) >= splat(V, k.special_bound);
    if (!util.any(special)) return y;
    return @select(f32, special, exp_special.special32(L, a.poly, a.n, a.e, special, a.scale) - splat(V, 1), y);
}

inline fn parts32(comptime L: comptime_int, x: @Vector(L, f32)) Parts(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    // x = n ln2 + r, r in [-ln2/2, ln2/2]
    const n = @round(x * splat(V, k.inv_ln2));
    var r = madd(-n, splat(V, k.ln2_hi), x);
    r = madd(-n, splat(V, k.ln2_lo), r);
    const ni: @Vector(L, i32) = @intFromFloat(@select(f32, @abs(n) <= splat(V, k.scale_bound), n, splat(V, 0)));
    const e = @as(U, @bitCast(ni)) << @splat(23);
    const scale: V = @bitCast(e +% splat(U, k.exponent_bias));
    // expm1(r) ~ r + r^2 P(r)
    const r2 = r * r;
    const r4 = r2 * r2;
    const p01 = madd(r, splat(V, k.c1), splat(V, k.c0));
    const p23 = madd(r, splat(V, k.c3), splat(V, k.c2));
    var poly = madd(r2, p23, p01);
    poly = madd(r4, splat(V, k.c4), poly);
    poly = madd(r2, poly, r);
    return .{ .n = n, .scale = scale, .poly = poly, .e = e };
}
