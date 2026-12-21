//! `√(x² + y²)` as a vector kernel, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/hypot.c` (`f64`) and
//! `la/hypotf.c` (`f32`), over `@Vector` in place of NEON. Within the
//! source's `TEST_ULP` plus rounding: 1.21 ulp.

const std = @import("std");
const util = @import("util.zig");

const madd = util.madd;
const splat = util.splat;

/// `hypot` as `map.eachPair` takes it.
pub fn Hypot(comptime T: type) type {
    return util.Binary(T, hypot);
}

fn Const(comptime T: type) type {
    return if (T == f64) struct {
        /// `0x1p-969`'s bits; `sqsum`'s bits less these from `thres` up
        /// (overflow, underflow, inf, NaN) take the scaled path.
        const tiny_bound = 0x0360000000000000;
        const thres = 0x7c90000000000000;
        /// The least symmetric power of two that keeps any square finite
        /// and normal enough.
        const scale = 0x1p-537;
        const inv_scale = 0x1p+537;
        const up = 0x1p+511;
        const down = 0x1p-459;
    } else struct {
        const tiny_bound = 0x0C800000;
        const thres = 0x73000000;
        const scale = 0x1p-75;
        const inv_scale = 0x1p+75;
        const up = 0x1p+60;
        const down = 0x1p-60;
    };
}

/// `√(x² + y²)` in every lane.
pub fn hypot(comptime L: comptime_int, comptime T: type, x: @Vector(L, T), y: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.hypotWith: f32 and f64 only");
    const V = @Vector(L, T);
    const U = @Vector(L, @Int(.unsigned, @bitSizeOf(T)));
    const k = Const(T);
    const sqsum = madd(y, y, x * x);
    const special = @as(U, @bitCast(sqsum)) -% splat(U, k.tiny_bound) >= splat(U, k.thres);
    if (!util.any(special)) return @sqrt(sqsum);
    // scaled by a power of two so the squares neither overflow nor underflow;
    // a NaN stays NaN (NEON's min and max keep it), an inf wins over it
    const ax = @abs(x);
    const ay = @abs(y);
    const lt = ax < ay;
    const amin = @select(T, lt, ax, ay);
    const amax = @select(T, lt, ay, ax);
    const big = amax > splat(V, k.up);
    const tiny = amin < splat(V, k.down);
    const scale = @select(T, big, splat(V, k.scale), @select(T, tiny, splat(V, k.inv_scale), splat(V, 1)));
    const inv = @select(T, big, splat(V, k.inv_scale), @select(T, tiny, splat(V, k.scale), splat(V, 1)));
    var r = @sqrt(sumSquares(L, T, amax * scale, amin * scale)) * inv;
    const inf = splat(V, std.math.inf(T));
    r = @select(T, @select(bool, ax == inf, ax == inf, ay == inf), inf, r);
    return @select(T, special, r, @sqrt(sqsum));
}

/// `a² + b²` for `a ≥ b ≥ 0`, as `(a - b)² + 2ab` where `2b ≥ a`, rounding
/// less there.
inline fn sumSquares(comptime L: comptime_int, comptime T: type, a: @Vector(L, T), b: @Vector(L, T)) @Vector(L, T) {
    const t1 = b + b;
    const t2 = a - b;
    return @select(T, t1 >= a, madd(t1, a, t2 * t2), madd(a, a, b * b));
}
