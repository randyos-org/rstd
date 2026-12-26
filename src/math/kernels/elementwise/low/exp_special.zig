//! `scale (1 + poly)` where `scale`, `2^n`, overflows: split in two factors.
//! Ported from Arm optimized-routines (commit 18338174, MIT):
//! `math/aarch64/advsimd/la/v_exp_special_case_inline.h` (`f64`) and
//! `v_expf_special_inline.h` (`f32`), for the exponentials.

const util = @import("util.zig");

const madd = util.madd;
const splat = util.splat;

/// `f64`: `n` the scale's exponent in the caller's units, `scale_bound` the
/// `|n|` past which even the split overflows.
pub fn special64(comptime L: comptime_int, poly: @Vector(L, f64), n: @Vector(L, f64), scale: @Vector(L, f64), scale_bound: f64) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    // 0x1p513, 0x1p769 and 0x1p-254 as offsets of the bits
    const b = @select(u64, n <= splat(V, 0), splat(U, 0x6000000000000000), splat(U, 0));
    const s1: V = @bitCast(splat(U, 0x7000000000000000) -% b);
    const s2: V = @bitCast(@as(U, @bitCast(scale)) -% splat(U, 0x3010000000000000) +% b);
    return @select(f64, @abs(n) > splat(V, scale_bound), s1 * s1, madd(s2, poly, s2) * s1);
}

/// `f32`: `e` the scale's exponent bits, `special` the lanes to split; the
/// others keep `scale (1 + poly)`, rounded once.
pub fn special32(comptime L: comptime_int, poly: @Vector(L, f32), n: @Vector(L, f32), e: @Vector(L, u32), special: @Vector(L, bool), scale: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const b = @select(u32, n <= splat(V, 0), splat(U, 0x82000000), splat(U, 0));
    const s1: V = @bitCast(b +% splat(U, 0x7f000000));
    const s2: V = @bitCast(e -% b);
    const r = @select(f32, special, madd(poly, s2, s2) * s1, madd(poly, scale, scale));
    // 192: the n past which even the split overflows
    return @select(f32, @abs(n) > splat(V, 0x1.8p+7), s1 * s1, r);
}
