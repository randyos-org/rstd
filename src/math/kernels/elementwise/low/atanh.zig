//! `atanh x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/atanh.c` (`f64`) and
//! `la/atanhf.c` (`f32`), over `@Vector` in place of NEON, on
//! `log1p.zig`'s helpers. Within the source's `TEST_ULP` plus rounding:
//! 3.31 ulp (`f64`), 2.94 (`f32`).

const std = @import("std");
const util = @import("util.zig");
const log1p = @import("log1p.zig");

const splat = util.splat;

/// `atanh` as `map.each` takes it.
pub fn Atanh(comptime T: type) type {
    return util.Unary(T, atanh);
}

/// `atanh x` in every lane of `x`.
pub fn atanh(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.atanhWith: f32 and f64 only");
    const V = @Vector(L, T);
    const B = @Int(.unsigned, @bitSizeOf(T));
    const U = @Vector(L, B);
    const sign = @as(U, @bitCast(x)) & splat(U, @as(B, 1) << (@bitSizeOf(T) - 1));
    const halfsign: V = @bitCast(sign | @as(U, @bitCast(splat(V, 0.5))));
    // atanh x = log1p(2|x| / (1 - |x|)) / 2, sign restored
    const ax = @abs(x);
    const r = (ax + ax) / (splat(V, 1) - ax);
    const y = halfsign * (if (T == f64) log1p.inline64(L, r, false) else log1p.inline32(L, r));
    // NaN from 1 in magnitude on (NaN too), ±inf at ±1
    const special = !(ax < splat(V, 1));
    if (!util.any(special)) return y;
    const inf: V = @bitCast(sign | @as(U, @bitCast(splat(V, std.math.inf(T)))));
    const s = @select(T, ax == splat(V, 1), inf, splat(V, std.math.nan(T)));
    return @select(T, special, s, y);
}
