//! `atan2(y, x)` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/atan2.c` (`f64`) and
//! `la/atan2f.c` (`f32`), over `@Vector` in place of NEON, on
//! `atan_poly.zig`. Lanes with a zero, infinity or NaN take
//! `std.math.atan2`, as the sources take the scalar `atan2`. Within the
//! source's `TEST_ULP` plus rounding: 1.97 ulp (`f64`), 2.13 (`f32`).

const std = @import("std");
const util = @import("util.zig");
const atan_poly = @import("atan_poly.zig");

const madd = util.madd;
const splat = util.splat;

/// `atan2` as `map.eachPair` takes it.
pub fn Atan2(comptime T: type) type {
    return util.Binary(T, atan2);
}

/// `atan2(y, x)` in every lane.
pub fn atan2(comptime L: comptime_int, comptime T: type, y: @Vector(L, T), x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.atan2With: f32 and f64 only");
    const V = @Vector(L, T);
    const B = @Int(.unsigned, @bitSizeOf(T));
    const U = @Vector(L, B);
    const ix: U = @bitCast(x);
    const iy: U = @bitCast(y);
    const sign = splat(U, @as(B, 1) << (@bitSizeOf(T) - 1));
    const sign_xy = (ix ^ iy) & sign;
    const ax = @abs(x);
    const ay = @abs(y);
    // z = -|x|/|y| (shift pi/2) where |y| > |x|, else |y|/|x|; less pi where x < 0
    const swap = ay > ax;
    const z = @select(T, swap, -ax, ay) / @select(T, swap, ay, ax);
    const shift = @select(T, x < splat(V, 0), splat(V, -2), splat(V, 0)) + @select(T, swap, splat(V, 1), splat(V, 0));
    const z2 = z * z;
    const p = atan_poly.p(L, T, z2);
    const r = madd(z * z2, p, madd(shift, splat(V, @as(T, 0x1.921fb54442d18p+0)), z));
    var out: V = @bitCast(@as(U, @bitCast(r)) ^ sign_xy);
    const special = zeroInfNan(L, T, ix) | zeroInfNan(L, T, iy);
    if (!util.any(special)) return out;
    inline for (0..L) |i| {
        if (special[i]) out[i] = std.math.atan2(y[i], x[i]);
    }
    return out;
}

/// Lanes of bits `i` that are a zero, an infinity or a NaN.
inline fn zeroInfNan(comptime L: comptime_int, comptime T: type, i: @Vector(L, @Int(.unsigned, @bitSizeOf(T)))) @Vector(L, bool) {
    const B = @Int(.unsigned, @bitSizeOf(T));
    const U = @Vector(L, B);
    const inf: B = @bitCast(std.math.inf(T));
    return (i +% i) -% splat(U, 1) >= splat(U, 2 *% inf -% 1);
}
