//! `eˣ` as a vector polynomial, ported from Arm optimized-routines (commit
//! 18338174, MIT): `math/aarch64/advsimd/la/exp.c` (`f64`) and `la/expf.c`
//! (`f32`), over `@Vector` in place of NEON.
//! Within the source's `TEST_ULP` plus rounding: 2.4 ulp (`f64`), 1.99
//! (`f32`). Each lane takes the special case alone (the source's `f64`
//! form takes it for the whole vector), so its bits are its own.

const util = @import("util.zig");
const table = @import("exp_table.zig");
const exp_special = @import("exp_special.zig");

const madd = util.madd;
const splat = util.splat;

/// `exp` as `map.each` takes it.
pub fn Exp(comptime T: type) type {
    return util.Unary(T, exp);
}

/// `eˣ` in every lane of `x`.
pub fn exp(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => exp32(L, x),
        f64 => exp64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.expWith: f32 and f64 only"),
    };
}

const f64_const = struct {
    /// `|x|` past which the scale overflows: `ln(2^1022)`.
    const special_bound = 0x1.6232bdd76683cp+9;
    /// `n` past which it overflows even split: 1280 `N`.
    const scale_bound = 163840.0;
    /// `N / ln 2`, `N` the table's size.
    const inv_ln2 = 0x1.71547652b82fep7;
    const ln2_hi = 0x1.62e42fefa39efp-8;
    const ln2_lo = 0x1.abc9e3b39803f3p-63;
    const shift = 0x1.8p+52;
    const c0 = 0x1.ffffffffffd43p-2;
    const c1 = 0x1.55555c75adbb2p-3;
    const c2 = 0x1.55555da646206p-5;
};

fn exp64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    // n = round(x / (ln2 / N)), r = x - n ln2 / N
    const z = madd(x, splat(V, k.inv_ln2), splat(V, k.shift));
    const u: U = @bitCast(z);
    const n = z - splat(V, k.shift);
    var r = madd(-n, splat(V, k.ln2_hi), x);
    r = madd(-n, splat(V, k.ln2_lo), r);
    const e = u << @splat(52 - table.bits);
    // exp(r) - 1 ~ r + c0 r^2 + c1 r^3 + c2 r^4
    const r2 = r * r;
    var poly = madd(r, splat(V, k.c1), splat(V, k.c0));
    poly = madd(r2, splat(V, k.c2), poly);
    poly = madd(poly, r2, r);
    // scale = 2^(n / N)
    var s: U = undefined;
    inline for (0..L) |i| s[i] = table.data[@as(u7, @truncate(u[i]))];
    const scale: V = @bitCast(s +% e);
    const out = madd(poly, scale, scale);
    const special = @abs(x) > splat(V, k.special_bound);
    if (!util.any(special)) return out;
    return @select(f64, special, exp_special.special64(L, poly, n, scale, k.scale_bound), out);
}

const f32_const = struct {
    /// `|x|` past which the scale overflows, about 87.69.
    const special_bound = 0x1.5ebb83cf2cf96p+6;
    /// `|n|` past which even the split overflows (`exp_special.special32`).
    const scale_bound = 0x1.8p+7;
    const inv_ln2 = 0x1.715476p+0;
    const ln2_hi = 0x1.62e4p-1;
    const ln2_lo = 0x1.7f7d1cp-20;
    const c0 = 0x1.0e4020p-7;
    const c1 = 0x1.573e2ep-5;
    const c2 = 0x1.555e66p-3;
    const c3 = 0x1.fffdb6p-2;
    const c4 = 0x1.ffffecp-1;
    const exponent_bias = 0x3f800000;
};

/// `x = n ln2 + r`: `n`, its exponent bits, `2^n` and `eʳ − 1`.
fn Parts32(comptime L: comptime_int) type {
    const V = @Vector(L, f32);
    return struct { n: V, e: @Vector(L, u32), scale: V, poly: V };
}

/// `eˣ` for `|x|` below the special bound: the source's `v_expf_inline`
/// (which takes `|x|` itself), shared with `cosh`.
pub inline fn fast32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const a = parts32(L, x);
    return madd(a.poly, a.scale, a.scale);
}

fn exp32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const a = parts32(L, x);
    const out = madd(a.poly, a.scale, a.scale);
    const special = @abs(x) >= splat(V, f32_const.special_bound);
    if (!util.any(special)) return out;
    return exp_special.special32(L, a.poly, a.n, a.e, special, a.scale);
}

inline fn parts32(comptime L: comptime_int, x: @Vector(L, f32)) Parts32(L) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    // exp(x) = 2^n (1 + poly(r)), x = n ln2 + r, r in [-ln2/2, ln2/2]
    const n = @round(x * splat(V, k.inv_ln2));
    var r = madd(-n, splat(V, k.ln2_hi), x);
    r = madd(-n, splat(V, k.ln2_lo), r);
    // lanes past the scale bound or NaN (NEON's conversion saturates) use no `e`
    const ni: @Vector(L, i32) = @intFromFloat(@select(f32, @abs(n) <= splat(V, k.scale_bound), n, splat(V, 0)));
    const e = @as(U, @bitCast(ni)) << @splat(23);
    const scale: V = @bitCast(e +% splat(U, k.exponent_bias));
    const r2 = r * r;
    const p = madd(r, splat(V, k.c0), splat(V, k.c1));
    var q = madd(r, splat(V, k.c2), splat(V, k.c3));
    q = madd(p, r2, q);
    const poly = madd(q, r2, splat(V, k.c4) * r);
    return .{ .n = n, .e = e, .scale = scale, .poly = poly };
}
