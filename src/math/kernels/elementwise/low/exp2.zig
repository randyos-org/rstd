//! `2ˣ` as a vector polynomial, ported from Arm optimized-routines (commit
//! 18338174, MIT): `math/aarch64/advsimd/la/exp2.c` (`f64`) and
//! `la/exp2f.c` (`f32`), over `@Vector` in place of NEON, with `exp`'s
//! table and special case. Within the source's `TEST_ULP` plus rounding:
//! 1.65 ulp (`f64`), 1.99 (`f32`).

const util = @import("util.zig");
const table = @import("exp_table.zig");
const exp_special = @import("exp_special.zig");

const madd = util.madd;
const splat = util.splat;

/// `exp2` as `map.each` takes it.
pub fn Exp2(comptime T: type) type {
    return util.Unary(T, exp2);
}

/// `2ˣ` in every lane of `x`.
pub fn exp2(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => exp2_32(L, x),
        f64 => exp2_64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.exp2With: f32 and f64 only"),
    };
}

const f64_const = struct {
    /// `|x|` past which the scale overflows: 1022.
    const special_bound = 0x1.ffp+9;
    /// `|n|` past which it overflows even split.
    const scale_bound = 0x1.4p+10;
    /// Rounds `x` to a multiple of `1/N`, `N` the table's size.
    const shift = 0x1.8p52 / @as(f64, 1 << table.bits);
    const c0 = 0x1.62e42fefa3686p-1;
    const c1 = 0x1.ebfbdff82c241p-3;
    const c2 = 0x1.c6b09b16de99ap-5;
    const c3 = 0x1.3b2abf5571ad8p-7;
};

fn exp2_64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    // n = round(x N) / N, r = x - n
    const z = splat(V, k.shift) + x;
    const u: U = @bitCast(z);
    const n = z - splat(V, k.shift);
    const r = x - n;
    // scale = 2^n
    const e = u << @splat(52 - table.bits);
    var s: U = undefined;
    inline for (0..L) |i| s[i] = table.data[@as(u7, @truncate(u[i]))];
    const scale: V = @bitCast(s +% e);
    // 2^r - 1 ~ r (c0 + c1 r + c2 r^2 + c3 r^3)
    const r2 = r * r;
    const poly = r * madd(madd(splat(V, k.c3), r, splat(V, k.c2)), r2, madd(splat(V, k.c1), r, splat(V, k.c0)));
    const out = madd(scale, poly, scale);
    const special = @abs(x) > splat(V, k.special_bound);
    if (!util.any(special)) return out;
    return @select(f64, special, exp_special.special64(L, poly, n, scale, k.scale_bound), out);
}

const f32_const = struct {
    /// `|x|` past which the scale overflows: 126.5.
    const special_bound = 0x1.fap+6;
    /// `|n|` past which even the split overflows (`exp_special.special32`).
    const scale_bound = 0x1.8p+7;
    const c0 = 0x1.59977ap-10;
    const c1 = 0x1.3ce9e4p-7;
    const c2 = 0x1.c6bd32p-5;
    const c3 = 0x1.ebf9bcp-3;
    const c4 = 0x1.62e422p-1;
    const exponent_bias = 0x3f800000;
};

fn exp2_32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    // 2^x = 2^n (1 + poly(r)), x = n + r, r in [-1/2, 1/2]
    const n = @round(x);
    const r = x - n;
    // lanes past the scale bound or NaN (NEON's conversion saturates) use no `e`
    const ni: @Vector(L, i32) = @intFromFloat(@select(f32, @abs(n) <= splat(V, k.scale_bound), n, splat(V, 0)));
    const e = @as(U, @bitCast(ni)) << @splat(23);
    const scale: V = @bitCast(e +% splat(U, k.exponent_bias));
    const r2 = r * r;
    const p = madd(r, splat(V, k.c0), splat(V, k.c1));
    var q = madd(r, splat(V, k.c2), splat(V, k.c3));
    q = madd(p, r2, q);
    const poly = madd(q, r2, r * splat(V, k.c4));
    const out = madd(poly, scale, scale);
    const special = @abs(x) >= splat(V, k.special_bound);
    if (!util.any(special)) return out;
    return exp_special.special32(L, poly, n, e, special, scale);
}
