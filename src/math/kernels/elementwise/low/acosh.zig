//! `acosh x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/acosh.c` (`f64`) and
//! `la/acoshf.c` (`f32`), over `@Vector` in place of NEON, on `log1p.zig`'s
//! helpers. Within the source's `TEST_ULP` plus rounding: 3.03 ulp (`f64`),
//! 3.22 (`f32`).

const std = @import("std");
const util = @import("util.zig");
const log1p = @import("log1p.zig");

const splat = util.splat;

/// `acosh` as `map.each` takes it.
pub fn Acosh(comptime T: type) type {
    return util.Unary(T, acosh);
}

/// `acosh x` in every lane of `x`.
pub fn acosh(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => acosh32(L, x),
        f64 => acosh64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.acoshWith: f32 and f64 only"),
    };
}

fn acosh64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    // acosh x = log1p(x - 1 + √((x + 1)(x - 1)))
    const xm1 = x - splat(V, 1);
    const y = xm1 + @sqrt((x + splat(V, 1)) * xm1);
    // below 1 (zeros and negatives too), from 2^511 up, inf and NaN
    const special = @as(U, @bitCast(x)) -% splat(U, 0x3ff0000000000000) >= splat(U, 0x1ff0000000000000);
    if (!util.any(special)) return log1p.inline64(L, y, true);
    // past 2^511, where x² overflows: log x + ln2
    const t = log1p.inline64(L, @select(f64, special, x, y), true);
    const r = @select(f64, special, t + splat(V, std.math.ln2), t);
    const inf = splat(V, std.math.inf(f64));
    const s = @select(f64, x == inf, inf, r);
    return @select(f64, x < splat(V, 1), splat(V, std.math.nan(f64)), s);
}

fn acosh32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const xm1 = x - splat(V, 1);
    const y = xm1 + @sqrt(xm1 * (x + splat(V, 1)));
    // below 1, from √FLT_MAX up (inf and NaN too)
    const special = @as(U, @bitCast(x)) -% splat(U, 0x3f800000) >= splat(U, 0x20000000);
    if (!util.any(special)) return log1p.inline32(L, y);
    // log1p x + ln2 past the bound, NaN below 1, inf and NaN as they are
    const r = log1p.inline32(L, @select(f32, special, x, y));
    var add = @select(f32, x < splat(V, std.math.inf(f32)), splat(V, std.math.ln2), x);
    add = @select(f32, x < splat(V, 1), splat(V, std.math.nan(f32)), add);
    return r + @select(f32, special, add, splat(V, 0));
}
