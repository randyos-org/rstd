//! The trigonometric functions' large-argument path, ported from Arm
//! optimized-routines (commit 18338174, MIT):
//! `math/aarch64/advsimd/la/v_trig_fallback.h` (`f64`: `x = k π/128 + r`)
//! and `v_trigf_fallback.h` (`f32`: `x = (k + y) π/4`), over `@Vector` in
//! place of NEON: the reduction, `sin r` and `cos r − 1`, and `k`'s table.

const util = @import("util.zig");
const table = @import("trig_table.zig");

const madd = util.madd;
const splat = util.splat;

/// `x` reduced: `k` (mod 256 for `f64`, mod 8 for `f32`) and the remainder
/// `hi + lo` (`lo` is 0 in `f64`'s fast form).
pub fn Reduced(comptime L: comptime_int, comptime T: type) type {
    return struct { k: @Vector(L, @Int(.unsigned, @bitSizeOf(T))), hi: @Vector(L, T), lo: @Vector(L, T) };
}

/// `sin r` and `cos r − 1`, or `sin k` and `cos k`.
pub fn SinCos(comptime L: comptime_int, comptime T: type) type {
    return struct { sin: @Vector(L, T), cos: @Vector(L, T) };
}

fn Pair(comptime V: type) type {
    return struct { hi: V, lo: V };
}

/// `a b` exactly, as the rounded product and its fused residual.
inline fn twoProd(a: anytype, b: @TypeOf(a)) Pair(@TypeOf(a)) {
    const hi = a * b;
    return .{ .hi = hi, .lo = madd(a, b, -hi) };
}

/// `a + b` exactly where `|a| ≥ |b|`.
inline fn fastTwoSum(a: anytype, b: @TypeOf(a)) Pair(@TypeOf(a)) {
    const hi = a + b;
    return .{ .hi = hi, .lo = b - (hi - a) };
}

/// The integer `kd` holds: always in range here, 0 past it (where NEON's
/// conversion saturates).
inline fn toInt(comptime L: comptime_int, comptime I: type, kd: anytype) @Vector(L, I) {
    const V = @TypeOf(kd);
    const bound: @typeInfo(V).vector.child = @floatFromInt(1 << (@bitSizeOf(I) - 2));
    return @intFromFloat(@select(@typeInfo(V).vector.child, @abs(kd) < splat(V, bound), kd, splat(V, 0)));
}

const r64 = struct {
    const s1 = -0x1.5555555555555p-3;
    const s2 = 0x1.11111110efcdap-7;
    const s3 = -0x1.a019249e23866p-13;
    const c0 = -0x1p-1;
    const c1 = 0x1.5555555549e76p-5;
    const c2 = -0x1.6c165d6952a53p-10;
    const pio128 = 0x1.921fb54442d18p-6;
    const pio128_lo = 0x1.1a62633145c07p-60;
    /// Rounds a sum below `2^51` to the nearest integer, ties to even.
    const shift = 0x1.8p52;
};

/// Finite `x` as `k π/128 + r`; `accurate` keeps `r`'s low part (Arm's
/// `WANT_ACCURATE_REDUCTION`).
pub fn reduce64(comptime L: comptime_int, x: @Vector(L, f64), comptime accurate: bool) Reduced(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const I = @Vector(L, i64);
    const k = r64;
    // |x| into [2^62, 2^78) by its exponent; the sign bit falls out of the
    // row index's mask
    const ix: U = @bitCast(x);
    const e: I = @bitCast((ix >> @splat(52)) -% splat(U, 1023 + 62));
    const row = (e >> @splat(4)) +% splat(I, 3);
    var d: [4]V = undefined;
    inline for (0..L) |i| {
        const t = table.one_twenty_eight_over_pi[@as(u6, @truncate(@as(u64, @bitCast(row[i]))))];
        inline for (0..4) |j| d[j][i] = t[j];
    }
    const exponent: U = @bitCast(((e & splat(I, 15)) + splat(I, 1023 + 62)) << @splat(52));
    const xr: V = @bitCast(exponent | (ix & splat(U, 0x800fffffffffffff)));
    const ph = twoProd(xr, d[0]);
    const pm = twoProd(xr, d[1]);
    const pl = twoProd(xr, d[2]);
    // ph.hi is a multiple of 2^8: k mod 256 lies in ph.lo + pm.hi
    const kd = (ph.lo + pm.hi + splat(V, k.shift)) - splat(V, k.shift);
    const y_hi = (ph.lo - kd) + pm.hi;
    const y_mid = fastTwoSum(pm.lo, pl.hi);
    const y_l = madd(xr, d[3], pl.lo);
    const kk: U = @bitCast(toInt(L, i64, kd));
    if (!accurate) {
        const y = y_hi + y_mid.hi;
        const lo = (y_mid.lo + y_l) * splat(V, k.pio128);
        return .{ .k = kk, .hi = madd(y, splat(V, k.pio128), lo), .lo = splat(V, 0) };
    }
    const u = fastTwoSum(y_hi, y_mid.hi);
    const u_lo = u.lo + (y_mid.lo + y_l);
    const p = twoProd(u.hi, splat(V, k.pio128));
    var p_lo = madd(u.hi, splat(V, k.pio128_lo), p.lo);
    p_lo = madd(u_lo, splat(V, k.pio128), p_lo);
    const r = fastTwoSum(p.hi, p_lo);
    return .{ .k = kk, .hi = r.hi, .lo = r.lo };
}

/// `sin r` and `cos r − 1` for `r = hi + lo`; `accurate` applies `lo`.
pub fn eval64(comptime L: comptime_int, hi: @Vector(L, f64), lo: @Vector(L, f64), comptime accurate: bool) SinCos(L, f64) {
    const V = @Vector(L, f64);
    const k = r64;
    const r2 = hi * hi;
    const r3 = r2 * hi;
    var s = madd(r2, splat(V, k.s3), splat(V, k.s2));
    s = madd(r2, s, splat(V, k.s1));
    var c = madd(r2, splat(V, k.c2), splat(V, k.c1));
    c = madd(r2, c, splat(V, k.c0));
    if (!accurate) return .{ .sin = madd(r3, s, hi), .cos = c * r2 };
    // lo through the small-angle derivatives 1 and -r
    return .{ .sin = hi + madd(r3, s, lo), .cos = madd(-hi, lo, c * r2) };
}

/// `sin(k π/128)` and `cos(k π/128)`.
pub fn lookup64(comptime L: comptime_int, k: @Vector(L, u64)) SinCos(L, f64) {
    var out: SinCos(L, f64) = undefined;
    inline for (0..L) |i| {
        const t = table.sin_cos_k_pi_over_128[@as(u8, @truncate(k[i]))];
        out.sin[i] = t[0];
        out.cos[i] = t[1];
    }
    return out;
}

const r32 = struct {
    const pi_over_4_hi = 0x1.921fb6p-1;
    const pi_over_4_lo = -0x1.777a5cp-26;
    const s0 = -0x1.555546p-3;
    const s1 = 0x1.11076p-7;
    const s2 = -0x1.994eb4p-13;
    const c0 = -0x1p-1;
    const c1 = 0x1.55554ap-5;
    const c2 = -0x1.6c0c1ap-10;
    const c3 = 0x1.99e0eep-16;
};

/// Finite `x` as `(k + hi + lo) π/4`.
pub fn reduce32(comptime L: comptime_int, x: @Vector(L, f32)) Reduced(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const I = @Vector(L, i32);
    // |x| into [2^32, 2^40) by its exponent; the sign bit falls out of the
    // row index's mask
    const ix: U = @bitCast(x);
    const e: I = @bitCast((ix >> @splat(23)) -% splat(U, 127 + 32));
    const row = (e >> @splat(3)) +% splat(I, 3);
    var d: [4]V = undefined;
    inline for (0..L) |i| {
        const t = table.four_over_pi[@as(u4, @truncate(@as(u32, @bitCast(row[i]))))];
        inline for (0..4) |j| d[j][i] = t[j];
    }
    const exponent: U = @bitCast(((e & splat(I, 7)) + splat(I, 127 + 32)) << @splat(23));
    const xr: V = @bitCast(exponent | (ix & splat(U, 0x807fffff)));
    const ph = twoProd(xr, d[0]);
    const pm = twoProd(xr, d[1]);
    const pl = twoProd(xr, d[2]);
    // ph.hi is a multiple of 2^8: k mod 8 lies in ph.lo + pm.hi
    const kd = @round(ph.lo + pm.hi);
    const y_hi = (ph.lo - kd) + pm.hi;
    const y_mid = fastTwoSum(pm.lo, pl.hi);
    const y_l = madd(xr, d[3], pl.lo);
    const y = fastTwoSum(y_hi, y_mid.hi);
    return .{ .k = @bitCast(toInt(L, i32, kd)), .hi = y.hi, .lo = y.lo + (y_mid.lo + y_l) };
}

/// `sin r` and `cos r − 1` for `r = (hi + lo) π/4`.
pub fn eval32(comptime L: comptime_int, hi: @Vector(L, f32), lo: @Vector(L, f32)) SinCos(L, f32) {
    const V = @Vector(L, f32);
    const k = r32;
    const corr = madd(hi, splat(V, k.pi_over_4_lo), lo * splat(V, k.pi_over_4_hi));
    const r = madd(hi, splat(V, k.pi_over_4_hi), corr);
    const r2 = r * r;
    const r3 = r2 * r;
    var s = madd(r2, splat(V, k.s2), splat(V, k.s1));
    s = madd(r2, s, splat(V, k.s0));
    var c = madd(r2, splat(V, k.c3), splat(V, k.c2));
    c = madd(r2, c, splat(V, k.c1));
    c = madd(r2, c, splat(V, k.c0));
    return .{ .sin = madd(r3, s, r), .cos = c * r2 };
}

/// `sin(k π/4)` and `cos(k π/4)`.
pub fn lookup32(comptime L: comptime_int, k: @Vector(L, u32)) SinCos(L, f32) {
    var out: SinCos(L, f32) = undefined;
    inline for (0..L) |i| {
        const t = table.sin_cos_k_pi_over_4[@as(u3, @truncate(k[i]))];
        out.sin[i] = t[0];
        out.cos[i] = t[1];
    }
    return out;
}

/// `x = k + r`'s sines and cosines: `k`'s in `t`, `r`'s in `e` (`cos r − 1`).
pub fn Sum(comptime L: comptime_int, comptime T: type) type {
    return struct { t: SinCos(L, T), e: SinCos(L, T) };
}

/// Finite `x` reduced for the angle sums; `accurate` as `reduce64`'s.
pub fn sum(comptime L: comptime_int, comptime T: type, x: @Vector(L, T), comptime accurate: bool) Sum(L, T) {
    return switch (T) {
        f64 => s: {
            const red = reduce64(L, x, accurate);
            break :s .{ .t = lookup64(L, red.k), .e = eval64(L, red.hi, red.lo, accurate) };
        },
        f32 => s: {
            const red = reduce32(L, x);
            break :s .{ .t = lookup32(L, red.k), .e = eval32(L, red.hi, red.lo) };
        },
        else => unreachable,
    };
}

/// `sin(k + r) = cos k sin r + sin k (cos r − 1) + sin k`.
pub fn sinSum(comptime L: comptime_int, comptime T: type, s: Sum(L, T)) @Vector(L, T) {
    return switch (T) {
        f64 => madd(s.t.sin, s.e.cos, madd(s.t.cos, s.e.sin, s.t.sin)),
        f32 => sinLast(L, T, s),
        else => unreachable,
    };
}

/// `cos(k + r) = cos k (cos r − 1) − sin k sin r + cos k`.
pub fn cosSum(comptime L: comptime_int, comptime T: type, s: Sum(L, T)) @Vector(L, T) {
    return switch (T) {
        f64 => madd(-s.t.sin, s.e.sin, madd(s.e.cos, s.t.cos, s.t.cos)),
        f32 => cosLast(L, T, s),
        else => unreachable,
    };
}

/// `sinSum` with `sin k` added last, as `f32` and `tan` take it.
pub fn sinLast(comptime L: comptime_int, comptime T: type, s: Sum(L, T)) @Vector(L, T) {
    return madd(s.t.cos, s.e.sin, s.t.sin * s.e.cos) + s.t.sin;
}

/// `cosSum` with `cos k` added last, as `f32` and `tan` take it.
pub fn cosLast(comptime L: comptime_int, comptime T: type, s: Sum(L, T)) @Vector(L, T) {
    return madd(-s.t.sin, s.e.sin, s.t.cos * s.e.cos) + s.t.cos;
}
