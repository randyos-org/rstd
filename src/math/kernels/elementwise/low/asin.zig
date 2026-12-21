//! `asin x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/asin.c` (`f64`) and
//! `la/asinf.c` (`f32`), over `@Vector` in place of NEON. Within the
//! source's `TEST_ULP` plus rounding: 2.70 ulp (`f64`), 2.41 (`f32`).

const util = @import("util.zig");
const poly = @import("asin_poly.zig");

const madd = util.madd;
const splat = util.splat;

/// `asin` as `map.each` takes it.
pub fn Asin(comptime T: type) type {
    return util.Unary(T, asin);
}

/// `asin x` in every lane of `x`.
pub fn asin(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.asinWith: f32 and f64 only");
    const V = @Vector(L, T);
    const ax = @abs(x);
    // Q = z + z z2 P(z2): z2 = x², z = |x| below 1/2, else z2 = (1 - |x|) / 2,
    // z = √z2; NaN past 1 from the root
    const lt_half = ax < splat(V, 0.5);
    const z2 = @select(T, lt_half, x * x, madd(-ax, splat(V, 0.5), splat(V, 0.5)));
    const z = @select(T, lt_half, ax, @sqrt(z2));
    const p = if (T == f64) p64(L, z2) else p32(L, z2);
    const q = madd(z * z2, p, z);
    // asin |x| = Q below 1/2, else pi/2 - 2Q; sign copied
    const y = @select(T, lt_half, q, madd(-q, splat(V, 2), splat(V, @as(T, poly.pi_over_2))));
    return copySign(L, T, y, x);
}

/// `y` with `x`'s sign.
pub inline fn copySign(comptime L: comptime_int, comptime T: type, y: @Vector(L, T), x: @Vector(L, T)) @Vector(L, T) {
    const B = @Int(.unsigned, @bitSizeOf(T));
    const U = @Vector(L, B);
    const sign = splat(U, @as(B, 1) << (@bitSizeOf(T) - 1));
    return @bitCast((@as(U, @bitCast(y)) & ~sign) | (@as(U, @bitCast(x)) & sign));
}

/// Order-11 Estrin.
inline fn p64(comptime L: comptime_int, z2: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const c = poly.c64;
    const z4 = z2 * z2;
    const z8 = z4 * z4;
    const z16 = z8 * z8;
    const p03 = madd(z4, madd(z2, splat(V, c[3]), splat(V, c[2])), madd(z2, splat(V, c[1]), splat(V, c[0])));
    const p47 = madd(z4, madd(z2, splat(V, c[7]), splat(V, c[6])), madd(z2, splat(V, c[5]), splat(V, c[4])));
    const p811 = madd(z4, madd(z2, splat(V, c[11]), splat(V, c[10])), madd(z2, splat(V, c[9]), splat(V, c[8])));
    return madd(z16, p811, madd(z8, p47, p03));
}

/// Order-4 pairwise Horner.
inline fn p32(comptime L: comptime_int, z2: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const c = poly.c32;
    const z4 = z2 * z2;
    const p01 = madd(z2, splat(V, c[1]), splat(V, c[0]));
    const p23 = madd(z2, splat(V, c[3]), splat(V, c[2]));
    return madd(madd(splat(V, c[4]), z4, p23), z4, p01);
}
