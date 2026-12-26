//! `acos x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/acos.c` (`f64`) and
//! `la/acosf.c` (`f32`), over `@Vector` in place of NEON. Within the
//! source's `TEST_ULP` plus rounding: 1.50 ulp (`f64`), 1.32 (`f32`).

const util = @import("util.zig");
const poly = @import("asin_poly.zig");
const asin = @import("asin.zig");

const madd = util.madd;
const splat = util.splat;

/// `acos` as `map.each` takes it.
pub fn Acos(comptime T: type) type {
    return util.Unary(T, acos);
}

/// `acos x` in every lane of `x`.
pub fn acos(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.acosWith: f32 and f64 only");
    const V = @Vector(L, T);
    const ax = @abs(x);
    // Q = z + z³ P(z2): z2 = x², z = |x| to 1/2, else z2 = (1 - |x|) / 2,
    // z = √z2; NaN past 1 from the root
    const le_half = ax <= splat(V, 0.5);
    const z2 = @select(T, le_half, x * x, madd(-ax, splat(V, 0.5), splat(V, 0.5)));
    const z = @select(T, le_half, ax, @sqrt(z2));
    const q = if (T == f64) madd(z2 * z, p64(L, z2), z) else madd(z * z2, p32(L, z2), z);
    // acos x = pi/2 - sign(x) Q to 1/2, 2Q for x past it, pi - 2Q below -1/2
    const y = asin.copySign(L, T, q, x);
    const off = @select(T, x < splat(V, 0), splat(V, @as(T, poly.pi)), splat(V, 0));
    const mul = @select(T, le_half, splat(V, -1), splat(V, 2));
    const add = @select(T, le_half, splat(V, @as(T, poly.pi_over_2)), off);
    return madd(mul, y, add);
}

/// Order-11 Estrin, grouped as the source's `acos`.
inline fn p64(comptime L: comptime_int, z2: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const c = poly.c64;
    const z4 = z2 * z2;
    const z8 = z4 * z4;
    const p03 = madd(z4, madd(z2, splat(V, c[3]), splat(V, c[2])), madd(z2, splat(V, c[1]), splat(V, c[0])));
    const p47 = madd(z4, madd(z2, splat(V, c[7]), splat(V, c[6])), madd(z2, splat(V, c[5]), splat(V, c[4])));
    const p811 = madd(z4, madd(z2, splat(V, c[11]), splat(V, c[10])), madd(z2, splat(V, c[9]), splat(V, c[8])));
    return madd(z8, madd(z8, p811, p47), p03);
}

/// Order-4 Horner.
inline fn p32(comptime L: comptime_int, z2: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const c = poly.c32;
    var p = madd(splat(V, c[4]), z2, splat(V, c[3]));
    p = madd(z2, p, splat(V, c[2]));
    p = madd(z2, p, splat(V, c[1]));
    return madd(z2, p, splat(V, c[0]));
}
