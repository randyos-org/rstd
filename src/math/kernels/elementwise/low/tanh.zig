//! `tanh x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/tanh.c` (`f64`) and
//! `la/tanhf.c` (`f32`), over `@Vector` in place of NEON. Their `e2xm1`
//! helpers are `expm1.zig`'s on `2x` (`2/ln2` is `2 · 1/ln2` exactly), so
//! this takes that. Within the source's `TEST_ULP` plus rounding: 2.71 ulp
//! (`f64`), 2.59 (`f32`). `-0` stays `-0` (the source gives `+0`).

const util = @import("util.zig");
const expm1 = @import("expm1.zig");

const splat = util.splat;

/// `tanh` as `map.each` takes it.
pub fn Tanh(comptime T: type) type {
    return util.Unary(T, tanh);
}

/// `|x|` past which `tanh x` rounds to `±1`: about 18.8 (`f64`), 9.01 (`f32`).
fn bound(comptime T: type) T {
    return if (T == f64) 0x1.2cccccccccccdp+4 else 0x1.205966p+3;
}

/// `tanh x` in every lane of `x`.
pub fn tanh(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.tanhWith: f32 and f64 only");
    const V = @Vector(L, T);
    const U = @Vector(L, @Int(.unsigned, @bitSizeOf(T)));
    // tanh x = q / (q + 2), q = e^2x - 1
    const q = expm1.fast(L, T, x + x);
    const y = @select(T, x == splat(V, 0), x, q / (q + splat(V, 2)));
    const special = @abs(x) > splat(V, bound(T));
    if (!util.any(special)) return y;
    const sign = @as(U, @bitCast(x)) & splat(U, @as(@Int(.unsigned, @bitSizeOf(T)), 1) << (@bitSizeOf(T) - 1));
    const one: V = @bitCast(sign | @as(U, @bitCast(splat(V, 1))));
    return @select(T, special, one, y);
}
