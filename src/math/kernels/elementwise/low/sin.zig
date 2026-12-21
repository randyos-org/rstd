//! `sin x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/sin.c` (`f64`) and
//! `la/sinf.c` (`f32`), over `@Vector` in place of NEON, large arguments
//! through `trig_reduce.zig`. Within the source's `TEST_ULP` plus rounding:
//! 3.23 ulp (`f64`), 1.92 (`f32`). `-0` stays `-0` (the source's reduction
//! turns it into `+0`).

const std = @import("std");
const util = @import("util.zig");
const reduce = @import("trig_reduce.zig");

const madd = util.madd;
const splat = util.splat;

/// `sin` as `map.each` takes it.
pub fn Sin(comptime T: type) type {
    return util.Unary(T, sin);
}

/// `sin x` in every lane of `x`.
pub fn sin(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    const y = switch (T) {
        f32 => sin32(L, x),
        f64 => sin64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.sinWith: f32 and f64 only"),
    };
    return @select(T, x == splat(@Vector(L, T), 0), x, y);
}

/// `n`'s parity in the sign bit; `n` past the conversion's range (from
/// large arguments or NaN, which take other paths) counts as even.
inline fn odd(comptime L: comptime_int, comptime T: type, n: @Vector(L, T)) @Vector(L, @Int(.unsigned, @bitSizeOf(T))) {
    const V = @Vector(L, T);
    const I = @Int(.signed, @bitSizeOf(T));
    const bound: T = @floatFromInt(1 << (@bitSizeOf(T) - 2));
    const ni: @Vector(L, I) = @intFromFloat(@select(T, @abs(n) < splat(V, bound), n, splat(V, 0)));
    return @as(@Vector(L, @Int(.unsigned, @bitSizeOf(T))), @bitCast(ni)) << @splat(@bitSizeOf(T) - 1);
}

const f64_const = struct {
    const c0 = -0x1.555555555547bp-3;
    const c1 = 0x1.1111111108a4dp-7;
    const c2 = -0x1.a01a019936f27p-13;
    const c3 = 0x1.71de37a97d93ep-19;
    const c4 = -0x1.ae633919987c6p-26;
    const c5 = 0x1.60e277ae07cecp-33;
    const c6 = -0x1.9e9540300a1p-41;
    const inv_pi = 0x1.45f306dc9c883p-2;
    const pi_1 = 0x1.921fb54442d18p+1;
    const pi_2 = 0x1.1a62633145c06p-53;
    const pi_3 = 0x1.c1cd129024e09p-106;
    /// From here up: the large-argument path.
    const range = 0x1p23;
};

fn sin64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    const large = @abs(x) >= splat(V, k.range);
    // r = x - n π in [-π/2, π/2], n = round(x/π)
    const n = @round(x * splat(V, k.inv_pi));
    var r = madd(-n, splat(V, k.pi_1), x);
    r = madd(-n, splat(V, k.pi_2), r);
    r = madd(-n, splat(V, k.pi_3), r);
    const r2 = r * r;
    const r3 = r2 * r;
    const r4 = r2 * r2;
    const p01 = madd(r2, splat(V, k.c1), splat(V, k.c0));
    const p23 = madd(r2, splat(V, k.c3), splat(V, k.c2));
    const p45 = madd(r2, splat(V, k.c5), splat(V, k.c4));
    const p46 = madd(r4, splat(V, k.c6), p45);
    const p26 = madd(r4, p46, p23);
    const p06 = madd(r4, p26, p01);
    const y: V = @bitCast(@as(U, @bitCast(madd(r3, p06, r))) ^ odd(L, f64, n));
    if (!util.any(large)) return y;
    // sin(k π/128 + r) = cos k sin r + sin k (cos r - 1) + sin k
    const red = reduce.reduce64(L, x, false);
    const e = reduce.eval64(L, red.hi, red.lo, false);
    const t = reduce.lookup64(L, red.k);
    const big = madd(t.sin, e.cos, madd(t.cos, e.sin, t.sin));
    // infinities keep the fast path's NaN
    return @select(f64, large, @select(f64, @abs(x) < splat(V, std.math.inf(f64)), big, y), y);
}

const f32_const = struct {
    const c0 = -0x1.55554ep-3;
    const c1 = 0x1.110f22p-7;
    const c2 = -0x1.9f7cd6p-13;
    const c3 = 0x1.5e6364p-19;
    const inv_pi = 0x1.45f306p-2;
    const pi_1 = 0x1.921fb6p+1;
    const pi_2 = -0x1.777a5cp-24;
    const pi_3 = -0x1.ee59dap-49;
    /// From here up: the large-argument path.
    const range = 0x1p20;
};

fn sin32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    const large = @abs(x) >= splat(V, k.range);
    const n = @round(x * splat(V, k.inv_pi));
    var r = madd(-n, splat(V, k.pi_1), x);
    r = madd(-n, splat(V, k.pi_2), r);
    r = madd(-n, splat(V, k.pi_3), r);
    const r2 = r * r;
    const r3 = r2 * r;
    var p = madd(r2, splat(V, k.c3), splat(V, k.c2));
    p = madd(r2, p, splat(V, k.c1));
    p = madd(r2, p, splat(V, k.c0));
    const y: V = @bitCast(@as(U, @bitCast(madd(r3, p, r))) ^ odd(L, f32, n));
    if (!util.any(large)) return y;
    // sin((k + r') π/4) = cos k sin r + sin k (cos r - 1) + sin k
    const red = reduce.reduce32(L, x);
    const e = reduce.eval32(L, red.hi, red.lo);
    const t = reduce.lookup32(L, red.k);
    const big = madd(t.cos, e.sin, t.sin * e.cos) + t.sin;
    const inf = std.math.inf(f32);
    return @select(f32, large, @select(f32, @abs(x) == splat(V, inf), splat(V, std.math.nan(f32)), big), y);
}
