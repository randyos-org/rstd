//! `cosh x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/cosh.c` (`f64`, with its
//! own `exp_inline` on `exp_tail_table.zig`) and `la/coshf.c` (`f32`, on
//! `exp.zig`'s helper), over `@Vector` in place of NEON. Within the source's
//! `TEST_ULP` plus rounding: 2.63 ulp (`f64`), 2.39 (`f32`). `f64` takes
//! `e^|x|` where the source takes `eˣ`, so `cosh(-x)` is `cosh x` bit for bit.

const std = @import("std");
const util = @import("util.zig");
const exp = @import("exp.zig");
const table = @import("exp_tail_table.zig");

const madd = util.madd;
const splat = util.splat;

/// `cosh` as `map.each` takes it.
pub fn Cosh(comptime T: type) type {
    return util.Unary(T, cosh);
}

fn Const(comptime T: type) type {
    return if (T == f64) struct {
        /// `|x|` past which `exp` would overflow, about 708.40.
        const special_bound = 0x1.6232e147ae148p+9;
        /// `|x|` past which `cosh` is `inf`, about 710.5.
        const inf_bound = 0x1.634p+9;
        /// `cosh 9`, shifted slightly for accuracy.
        const cosh_9 = 0x1.fa7157c470f82p+11;
    } else struct {
        /// `|x|` from which `exp` would overflow, about 86.64.
        const special_bound = 0x1.5a92d8p+6;
        const inf_bound = 0x1.65a9fap+6;
        const cosh_9 = 0x1.fa715845p+11;
    };
}

/// `cosh x` in every lane of `x`.
pub fn cosh(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.coshWith: f32 and f64 only");
    const V = @Vector(L, T);
    const k = Const(T);
    const ax = @abs(x);
    // cosh x = t / 2 + 1 / (2 t) with t = e^|x|
    const t = expOf(L, T, ax);
    const y = t * splat(V, 0.5) + splat(V, 0.5) / t;
    const special = if (T == f64) ax > splat(V, k.special_bound) else ax >= splat(V, k.special_bound);
    if (!util.any(special)) return y;
    // cosh(a + 9) = cosh(a) e^9 once sinh and cosh round alike
    const s = expOf(L, T, ax - splat(V, 9)) * splat(V, k.cosh_9);
    const r = @select(T, ax > splat(V, k.inf_bound), splat(V, std.math.inf(T)), s);
    return @select(T, special, r, y);
}

inline fn expOf(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return if (T == f32) exp.fast32(L, x) else exp64(L, x);
}

const f64_const = struct {
    /// `N / ln 2`, `N` the table's size.
    const inv_ln2 = 0x1.71547652b82fep8;
    const ln2_hi = 0x1.62e42fefa39efp-9;
    const ln2_lo = 0x1.abc9e3b39803f3p-64;
    const shift = 0x1.8p+52;
    const c0 = 0x1.fffffffffffd4p-2;
    const c1 = 0x1.5555571d6b68cp-3;
    const c2 = 0x1.5555576a59599p-5;
};

/// `eˣ` below the special bound: the source's `exp_inline`.
inline fn exp64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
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
    // e^r - 1 ~ r + c0 r^2 + c1 r^3 + c2 r^4
    var poly = madd(r, splat(V, k.c2), splat(V, k.c1));
    poly = madd(poly, r, splat(V, k.c0));
    poly = madd(poly, r, splat(V, 1)) * r;
    // scale = 2^(n / N)
    var s: U = undefined;
    inline for (0..L) |i| s[i] = table.data[@as(u8, @truncate(u[i]))];
    const scale: V = @bitCast(s +% e);
    return madd(poly, scale, scale);
}
