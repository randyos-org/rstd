//! `tan x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/tan.c` (`f64`) and
//! `la/tanf.c` (`f32`), over `@Vector` in place of NEON, large arguments as
//! `sin x / cos x` through `trig_reduce.zig` (`f64`'s accurate reduction).
//! Within the source's `TEST_ULP` plus rounding: 3.49 ulp (`f64`), 3.46
//! (`f32`). `x` itself where `tan x` rounds to it near 0 (the source gives `+0`
//! for `f32`'s `-0` and 0 for `f64`'s smallest subnormals).

const std = @import("std");
const util = @import("util.zig");
const reduce = @import("trig_reduce.zig");

const madd = util.madd;
const splat = util.splat;

/// `tan` as `map.each` takes it.
pub fn Tan(comptime T: type) type {
    return util.Unary(T, tan);
}

/// `tan x` in every lane of `x`.
pub fn tan(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    const y = switch (T) {
        f32 => tan32(L, x),
        f64 => tan64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.tanWith: f32 and f64 only"),
    };
    // |x| below `tiny`: tan x rounds to x
    const tiny: T = if (T == f64) 0x1p-27 else 0x1p-13;
    return @select(T, @abs(x) < splat(@Vector(L, T), tiny), x, y);
}

/// `sin x` and `cos x` for the lanes past the fast range; NaN for infinities.
fn large(comptime L: comptime_int, comptime T: type, x: @Vector(L, T), num: @Vector(L, T), den: @Vector(L, T), past: @Vector(L, bool)) @Vector(L, T) {
    const V = @Vector(L, T);
    const s = reduce.sum(L, T, x, true);
    const q = @select(T, past, reduce.sinLast(L, T, s), num) / @select(T, past, reduce.cosLast(L, T, s), den);
    return @select(T, @abs(x) == splat(V, std.math.inf(T)), splat(V, std.math.nan(T)), q);
}

const f64_const = struct {
    const c = [9]f64{
        0x1.5555555555556p-2,  0x1.1111111110a63p-3,  0x1.ba1ba1bb46414p-5,
        0x1.664f47e5b5445p-6,  0x1.226e5e5ecdfa3p-7,  0x1.d6c7ddbf87047p-9,
        0x1.7ea75d05b583ep-10, 0x1.289f22964a03cp-11, 0x1.4e4fd14147622p-12,
    };
    const half_pi_hi = 0x1.921fb54442d18p0;
    const half_pi_lo = 0x1.1a62633145c07p-54;
    const two_over_pi = 0x1.45f306dc9c883p-1;
    /// Rounds a sum below `2^51` to the nearest integer, ties to even.
    const shift = 0x1.8p52;
    /// From here up: `sin x / cos x`.
    const range = 0x1p23;
};

/// `x = q π/2 + 2r`, `|r| ≤ π/8`: `tan r` by its polynomial, then the double
/// angle, inverted for odd `q`.
fn tan64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    const qs = madd(x, splat(V, k.two_over_pi), splat(V, k.shift));
    const q = qs - splat(V, k.shift);
    var r = madd(-q, splat(V, k.half_pi_hi), x);
    r = madd(-q, splat(V, k.half_pi_lo), r);
    r = r * splat(V, 0.5);
    const r2 = r * r;
    const r4 = r2 * r2;
    // Estrin on c[1..9]
    const p03 = madd(madd(splat(V, k.c[4]), r2, splat(V, k.c[3])), r4, madd(splat(V, k.c[2]), r2, splat(V, k.c[1])));
    const p47 = madd(madd(splat(V, k.c[8]), r2, splat(V, k.c[7])), r4, madd(splat(V, k.c[6]), r2, splat(V, k.c[5])));
    var p = madd(madd(p47, r4 * r4, p03), r2, splat(V, k.c[0]));
    p = madd(r2, p * r, r);
    // tan 2r = 2p / (1 - p²); -1 / tan 2r for odd q (qs's last bit)
    const n = madd(p, p, splat(V, -1));
    const d = p + p;
    const odd = (@as(U, @bitCast(qs)) & splat(U, 1)) != splat(U, 0);
    const num = @select(f64, odd, n, -d);
    const den = @select(f64, odd, d, n);
    const past = @abs(x) >= splat(V, k.range);
    if (!util.any(past)) return num / den;
    return large(L, f64, x, num, den, past);
}

const f32_const = struct {
    const c0 = 0x1.55555p-2;
    const c1 = 0x1.11166p-3;
    const c2 = 0x1.b88a78p-5;
    const c3 = 0x1.7b5756p-6;
    const c4 = 0x1.4ef4cep-8;
    const c5 = 0x1.0e1e74p-7;
    const inv_pio2 = 0x1.45f306p-1;
    const pio2_1 = -0x1.921fb6p+0;
    const pio2_2 = 0x1.777a5cp-25;
    const pio2_3 = 0x1.ee59dap-50;
    /// Rounds a sum below `2^22` to the nearest integer, ties to even.
    const shift = 0x1.8p+23;
    /// From here up: `sin x / cos x`.
    const range = 0x1p15;
};

/// `x = n π/2 + r`, `|r| ≤ π/4`: `tan r`, or `1 / tan(-r)` for odd `n`.
fn tan32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    const q = madd(x, splat(V, k.inv_pio2), splat(V, k.shift));
    const n = q - splat(V, k.shift);
    const odd = (@as(U, @bitCast(q)) & splat(U, 1)) != splat(U, 0);
    var r = madd(n, splat(V, k.pio2_1), x);
    r = madd(n, splat(V, k.pio2_2), r);
    r = madd(n, splat(V, k.pio2_3), r);
    const z = r * @select(f32, odd, splat(V, -1), splat(V, 1));
    const r2 = r * r;
    const r4 = r2 * r2;
    const p01 = madd(r2, splat(V, k.c1), splat(V, k.c0));
    const p23 = madd(r2, splat(V, k.c3), splat(V, k.c2));
    const p45 = madd(r2, splat(V, k.c5), splat(V, k.c4));
    const p = madd(r4 * r4, p45, madd(r4, p23, p01));
    const y = madd(r2 * z, p, z);
    const past = @abs(x) >= splat(V, k.range);
    if (!util.any(past)) return @select(f32, odd, splat(V, 1) / y, y);
    // 1 / y in the fast lanes as the source's special path computes it
    const q2 = large(L, f32, x, splat(V, 1), y, past);
    return @select(f32, @select(bool, odd, odd, past), q2, y);
}
