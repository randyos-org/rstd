//! `cos x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/cos.c` (`f64`) and
//! `la/cosf.c` (`f32`), over `@Vector` in place of NEON, through
//! `trig_fast.zig` and, for large arguments, `trig_reduce.zig`. Within the
//! source's `TEST_ULP` plus rounding: 3.28 ulp (`f64`), 2.19 (`f32`). 1 exactly
//! where `cos x` rounds to it near 0 (the source can give `1 - ulp` there).

const std = @import("std");
const util = @import("util.zig");
const fast = @import("trig_fast.zig");
const reduce = @import("trig_reduce.zig");

const madd = util.madd;
const splat = util.splat;

/// `cos` as `map.each` takes it.
pub fn Cos(comptime T: type) type {
    return util.Unary(T, cos);
}

/// `cos x` in every lane of `x`.
pub fn cos(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.elementwise.cosWith: f32 and f64 only");
    const V = @Vector(L, T);
    const k = fast.Const(T);
    // cos x = sin(x - (n - 1/2) π), negated for odd n = round(x/π + 1/2)
    const n = @round(madd(x, splat(V, k.inv_pi), splat(V, 0.5)));
    // |x| below `one`: cos x rounds to 1
    const one: T = if (T == f64) 0x1p-27 else 0x1p-12;
    const y = @select(T, @abs(x) < splat(V, one), splat(V, 1), fast.sinPi(L, T, x, n, n - splat(V, 0.5)));
    const large = @abs(x) >= splat(V, k.range);
    if (!util.any(large)) return y;
    // infinities keep the fast path's NaN
    const big = reduce.cosSum(L, T, reduce.sum(L, T, x, false));
    return @select(T, large, @select(T, @abs(x) < splat(V, std.math.inf(T)), big, y), y);
}
