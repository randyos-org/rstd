//! `asinh x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/asinh.c` (`f64`, on
//! `log_core.zig`) and `la/asinhf.c` (`f32`, on `log1p.zig`), over `@Vector`
//! in place of NEON. Within the source's `TEST_ULP` plus rounding: 2.87 ulp
//! (`f64`), 2.60 (`f32`).

const std = @import("std");
const util = @import("util.zig");
const log_core = @import("log_core.zig");
const log = @import("log.zig");
const log1p = @import("log1p.zig");
const asin = @import("asin.zig");

const madd = util.madd;
const splat = util.splat;

/// `asinh` as `map.each` takes it.
pub fn Asinh(comptime T: type) type {
    return util.Unary(T, asinh);
}

/// `asinh x` in every lane of `x`.
pub fn asinh(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => asinh32(L, x),
        f64 => asinh64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.asinhWith: f32 and f64 only"),
    };
}

/// Remez for `(asinh(√x) - √x) / x^(3/2)`, `c[0]` first.
const c64 = [18]f64{
    -0x1.55555555554a7p-3,  0x1.3333333326c7p-4,   -0x1.6db6db68332e6p-5,  0x1.f1c71b26fb40dp-6,
    -0x1.6e8b8b654a621p-6,  0x1.1c4daa9e67871p-6,  -0x1.c9871d10885afp-7,  0x1.7a16e8d9d2ecfp-7,
    -0x1.3ddca533e9f54p-7,  0x1.0becef748dafcp-7,  -0x1.b90c7099dd397p-8,  0x1.541f2bb1ffe51p-8,
    -0x1.d217026a669ecp-9,  0x1.0b5c7977aaf7p-9,   -0x1.e0f37daef9127p-11, 0x1.388b5fe542a6p-12,
    -0x1.021a48685e287p-14, 0x1.93d4ba83d34dap-18,
};

const ln2_64 = 0x1.62e42fefa39efp-1;

fn asinh64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const ax = @abs(x);
    const gt1 = ax >= splat(V, 1);
    // |x| >= 1: log(|x| + √(x² + 1))
    var y1 = splat(V, 0);
    if (util.any(gt1)) y1 = log_core.normal64(L, ax + @sqrt(madd(ax, ax, splat(V, 1))), log.base64);
    // |x| < 1: |x| + |x|³ P(x²), order-17 pairwise Horner
    var y2 = splat(V, 0);
    if (util.any(!gt1)) {
        const x2 = ax * ax;
        const z2 = x2 * x2;
        var pairs: [9]V = undefined;
        inline for (0..9) |j| pairs[j] = madd(x2, splat(V, c64[2 * j + 1]), splat(V, c64[2 * j]));
        var p = pairs[8];
        inline for (1..9) |j| p = madd(z2, p, pairs[8 - j]);
        y2 = madd(p, ax * x2, ax);
    }
    const y = @select(f64, gt1, y1, y2);
    // past 2^511, where x² overflows: log|x| + ln2
    const special = ax >= splat(V, 0x1p511);
    if (!util.any(special)) return asin.copySign(L, f64, y, x);
    const big = log_core.normal64(L, ax, log.base64) + splat(V, ln2_64);
    const inf = splat(V, std.math.inf(f64));
    const s = @select(f64, ax == inf, inf, big);
    return asin.copySign(L, f64, @select(f64, special, s, y), x);
}

fn asinh32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const ax = @abs(x);
    const iax: U = @bitCast(ax);
    const sign = @as(U, @bitCast(x)) ^ iax;
    // asinh x = log1p(x + x² / (1 + √(x² + 1))) for x > 0
    const t = splat(V, 1) + @sqrt(madd(ax, ax, splat(V, 1)));
    const y = ax + ax * ax / t;
    // from √FLT_MAX up (inf and NaN too) x² overflows: log1p|x| + ln2
    const special = iax >= splat(U, 0x5f800000);
    if (!util.any(special)) return @bitCast(sign ^ @as(U, @bitCast(log1p.inline32(L, y))));
    const r = log1p.inline32(L, @select(f32, special, ax, y));
    const add = @select(f32, ax < splat(V, std.math.inf(f32)), splat(V, std.math.ln2), ax);
    return @bitCast(sign ^ @as(U, @bitCast(@select(f32, special, r + add, r))));
}
