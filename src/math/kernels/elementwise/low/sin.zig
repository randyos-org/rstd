//! `sin x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/sin.c` (`f64`) and
//! `la/sinf.c` (`f32`), over `@Vector` in place of NEON, through
//! `trig_fast.zig` and, for large arguments, `trig_reduce.zig`. Within the
//! source's `TEST_ULP` plus rounding: 3.23 ulp (`f64`), 1.92 (`f32`). `-0`
//! stays `-0` (the source's reduction turns it into `+0`).

const std = @import("std");
const util = @import("util.zig");
const fast = @import("trig_fast.zig");
const reduce = @import("trig_reduce.zig");

const splat = util.splat;

/// `sin` as `map.each` takes it.
pub fn Sin(comptime T: type) type {
    return util.Unary(T, sin);
}

/// `sin x` in every lane of `x`.
pub fn sin(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.sinWith: f32 and f64 only");
    const V = @Vector(L, T);
    const k = fast.Const(T);
    const n = @round(x * splat(V, k.inv_pi));
    const y = @select(T, x == splat(V, 0), x, fast.sinPi(L, T, x, n, n));
    const large = @abs(x) >= splat(V, k.range);
    if (!util.any(large)) return y;
    // infinities keep the fast path's NaN
    const big = reduce.sinSum(L, T, reduce.sum(L, T, x, false));
    return @select(T, large, @select(T, @abs(x) < splat(V, std.math.inf(T)), big, y), y);
}
