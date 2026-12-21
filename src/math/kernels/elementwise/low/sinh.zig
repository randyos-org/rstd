//! `sinh x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/sinh.c` (`f64`) and
//! `la/sinhf.c` (`f32`), over `@Vector` in place of NEON, on `expm1.zig`'s
//! helper. Within the source's `TEST_ULP` plus rounding: 2.53 ulp (`f64`),
//! 2.26 (`f32`).

const std = @import("std");
const util = @import("util.zig");
const expm1 = @import("expm1.zig");

const splat = util.splat;

/// `sinh` as `map.each` takes it.
pub fn Sinh(comptime T: type) type {
    return util.Unary(T, sinh);
}

fn Const(comptime T: type) type {
    return if (T == f64) struct {
        /// `|x|` from which `expm1` would overflow, about 709.09.
        const special_bound = 0x1.628b76e3a7b61p+9;
        /// `|x|` past which `sinh` is `inf`, about 710.5.
        const inf_bound = 0x1.634p+9;
        /// `cosh 9`, shifted slightly for accuracy.
        const cosh_9 = 0x1.fa7157c470f82p+11;
    } else struct {
        const special_bound = 0x1.61814ap+6;
        const inf_bound = 0x1.65a9fap+6;
        const cosh_9 = 0x1.fa715845p+11;
    };
}

/// `sinh x` in every lane of `x`.
pub fn sinh(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.sinhWith: f32 and f64 only");
    const V = @Vector(L, T);
    const U = @Vector(L, @Int(.unsigned, @bitSizeOf(T)));
    const k = Const(T);
    const ax = @abs(x);
    const sign = @as(U, @bitCast(x)) ^ @as(U, @bitCast(ax));
    const halfsign: V = @bitCast(sign | @as(U, @bitCast(splat(V, 0.5))));
    // sinh x = (t + t / (t + 1)) / 2 with t = expm1 |x|, sign restored
    const t = expm1.fast(L, T, ax);
    const y = (t + t / (t + splat(V, 1))) * halfsign;
    const special = ax >= splat(V, k.special_bound);
    if (!util.any(special)) return y;
    // sinh(a + 9) = sinh(a) e^9 once sinh and cosh round alike
    const s = expm1.fast(L, T, ax - splat(V, 9)) * splat(V, k.cosh_9);
    const r = @select(T, ax > splat(V, k.inf_bound), splat(V, std.math.inf(T)), s);
    return @select(T, special, @as(V, @bitCast(sign | @as(U, @bitCast(r)))), y);
}
