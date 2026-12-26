//! `atan x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/atan.c` (`f64`) and
//! `la/atanf.c` (`f32`), over `@Vector` in place of NEON, on
//! `atan_poly.zig`. Within the source's `TEST_ULP` plus rounding: 2.45 ulp
//! (`f64`), 2.12 (`f32`). `-0` stays `-0` (the source's `f32` gives `+0`).

const util = @import("util.zig");
const atan_poly = @import("atan_poly.zig");

const madd = util.madd;
const splat = util.splat;

/// `atan` as `map.each` takes it.
pub fn Atan(comptime T: type) type {
    return util.Unary(T, atan);
}

/// `atan x` in every lane of `x`.
pub fn atan(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.atanWith: f32 and f64 only");
    const V = @Vector(L, T);
    const B = @Int(.unsigned, @bitSizeOf(T));
    const U = @Vector(L, B);
    // atan x = ±pi/2 + atan(-1/x) past ±1, z = -1/x there and x below
    const red = @abs(x) > splat(V, 1);
    const z = @select(T, red, splat(V, -1) / x, x);
    const sign = @as(U, @bitCast(x)) & splat(U, @as(B, 1) << (@bitSizeOf(T) - 1));
    const half_pi: V = @bitCast(@as(U, @bitCast(splat(V, @as(T, 0x1.921fb54442d18p+0)))) ^ sign);
    const shift = @select(T, red, half_pi, splat(V, 0));
    const z2 = z * z;
    const p = atan_poly.p(L, T, z2);
    // shift + z + z³ P(z²)
    const y = if (T == f64)
        madd(-z, madd(-z2, p, splat(V, -1)), shift)
    else
        madd(z * z2, p, shift + z);
    return @select(T, x == splat(V, 0), x, y);
}
