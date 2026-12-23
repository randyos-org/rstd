//! `pow`'s scalar `f64` fallback, ported from Arm optimized-routines (commit
//! 18338174, MIT): `pow_scalar_special_case` of
//! `math/aarch64/advsimd/la/pow.c` and `log_inline`, `exp_inline` and
//! `special_case` of `finite_pow.h`, `checkint` and `zeroinfnan` of
//! `math/pow_common.h`.

const std = @import("std");
const log_table = @import("pow_log_table.zig");
const exp_table = @import("pow_exp_table.zig");

/// `finite_pow.h`'s `Off`: the bits `x` is reduced from.
pub const off = 0x3fe6955500000000;
pub const ln2_hi = 0x1.62e42fefa3800p-1;
pub const ln2_lo = 0x1.ef35793c76730p-45;
/// `N/ln2` and `ln2/N` in two parts, `N` the exp table's size.
pub const inv_ln2_n = 0x1.71547652b82fep0 * @as(f64, 1 << exp_table.bits);
pub const ln2_hi_n = 0x1.62e42fefc0000p-9;
pub const ln2_lo_n = -0x1.c610ca86c3899p-45;
/// Added and taken away, rounds to the nearest integer, ties to even.
pub const shift = 0x1.8p52;

/// `v_pow_log_data.c`'s polynomial.
const as = [_]f64{ -0x1p-1, -0x1.555555555556p-1, 0x1.0000000000006p-1, 0x1.999999959554ep-1, -0x1.555555529a47ap-1, -0x1.2495b9b4845e9p0, 0x1.0002b8b263fc3p0 };
/// `v_pow_exp_data.c`'s.
const cs = [_]f64{ 0x1.fffffffffffd4p-2, 0x1.5555571d6ef9p-3, 0x1.5555576a5adcep-5 };

const sign_bias_neg: u64 = 0x800 << exp_table.bits;
const small_exp = 0x3c9; // top12(0x1p-54)
const thres_exp = 0x03f; // top12(512.0) less it
const small_pow_x = 0x001; // top12(0x1p-126)
const thres_pow_x = 0x7fe; // top12(inf) less it
const small_pow_y = 0x3be; // top12(0x1.e7b6p-65)
const thres_pow_y = 0x080; // top12(0x1.749p62) less it

inline fn bits(x: f64) u64 {
    return @bitCast(x);
}

inline fn top12(x: f64) u32 {
    return @intCast(bits(x) >> 52);
}

/// 0 for no integer, 1 for an odd one, 2 for an even one, of the bits of a
/// nonzero finite `y`.
fn checkint(iy: u64) u2 {
    const e: u32 = @intCast((iy >> 52) & 0x7ff);
    if (e < 0x3ff) return 0;
    if (e > 0x3ff + 52) return 2;
    const s: u6 = @intCast(0x3ff + 52 - e);
    if ((iy & ((@as(u64, 1) << s) - 1)) != 0) return 0;
    if ((iy & (@as(u64, 1) << s)) != 0) return 1;
    return 2;
}

/// Whether `i` is the bits of a zero, an infinity or a NaN.
fn zeroinfnan(i: u64) bool {
    return (2 *% i -% 1) >= (2 *% bits(std.math.inf(f64)) -% 1);
}

/// `pow_scalar_special_case`: `xʸ` for any `x` and `y`.
pub fn special(x: f64, y: f64) f64 {
    var sign_bias: u64 = 0;
    var ix = bits(x);
    const iy = bits(y);
    var topx = top12(x);
    const topy = top12(y);
    // x under 0x1p-126, infinite or NaN; |y| under 0x1p-65, from 0x1p63 or NaN
    if ((topx -% small_pow_x) >= thres_pow_x or ((topy & 0x7ff) -% small_pow_y) >= thres_pow_y) {
        if (zeroinfnan(iy)) {
            if (2 *% iy == 0) return if (std.math.isSignalNan(x)) x + y else 1.0;
            if (ix == bits(1.0)) return if (std.math.isSignalNan(y)) x + y else 1.0;
            const inf2 = 2 *% bits(std.math.inf(f64));
            if (2 *% ix > inf2 or 2 *% iy > inf2) return x + y;
            if (2 *% ix == 2 *% bits(1.0)) return 1.0;
            // |x| < 1 and y = inf, or |x| > 1 and y = -inf
            if ((2 *% ix < 2 *% bits(1.0)) == ((iy >> 63) == 0)) return 0.0;
            return y * y;
        }
        if (zeroinfnan(ix)) {
            var x2 = x * x;
            if ((ix >> 63) != 0 and checkint(iy) == 1) x2 = -x2;
            return if ((iy >> 63) != 0) 1 / x2 else x2;
        }
        // nonzero finite x and y; a negative x takes an integer y, else NaN
        if ((ix >> 63) != 0) {
            const yint = checkint(iy);
            if (yint == 0) return std.math.nan(f64);
            if (yint == 1) sign_bias = sign_bias_neg;
            ix &= 0x7fffffffffffffff;
            topx &= 0x7ff;
        }
        // |y| past 1075 ln2 2^53: inf or 0; under 2^-54 / 1075: 1
        if (((topy & 0x7ff) -% small_pow_y) >= thres_pow_y) {
            if (ix == bits(1.0)) return 1.0;
            if ((topy & 0x7ff) < small_pow_y) return 1.0;
            return if ((ix > bits(1.0)) == (topy < 0x800)) std.math.inf(f64) else 0;
        }
        if (topx == 0) {
            // subnormal x, normalized: its exponent negative
            ix = bits(x * 0x1p52) & 0x7fffffffffffffff;
            ix -%= 52 << 52;
        }
    }
    const l = logInline(ix);
    const ehi = y * l.hi;
    const elo = y * l.lo + @mulAdd(f64, y, l.hi, -ehi);
    return expInline(ehi, elo, sign_bias);
}

/// `log_inline`: `log x = hi + lo` for `x`'s bits `ix`, subnormals normalized
/// with the sign bit in the exponent.
fn logInline(ix: u64) struct { hi: f64, lo: f64 } {
    const tmp = ix -% off;
    const t = log_table.data[@as(u7, @truncate(tmp >> (52 - log_table.bits)))];
    const k = @as(i64, @bitCast(tmp)) >> 52;
    const z: f64 = @bitCast(ix -% (tmp & (0xfff << 52)));
    const kd: f64 = @floatFromInt(k);
    // log(x) = k ln2 + log(c) + log1p(z/c - 1); z/c - 1 is exact
    const r = @mulAdd(f64, z, t.invc, -1.0);
    const t1 = kd * ln2_hi + t.logc;
    const t2 = t1 + r;
    const lo1 = kd * ln2_lo + t.logctail;
    const lo2 = t1 - t2 + r;
    const ar = as[0] * r;
    const ar2 = r * ar;
    const ar3 = r * ar2;
    const hi = t2 + ar2;
    const lo3 = @mulAdd(f64, ar, r, -ar2);
    const lo4 = t2 - hi + ar2;
    // log1p(r) - r - A[0] r^2
    const p = ar3 * (as[1] + r * as[2] + ar2 * (as[3] + r * as[4] + ar2 * (as[5] + r * as[6])));
    const lo = lo1 + lo2 + lo3 + lo4 + p;
    const y = hi + lo;
    return .{ .hi = y, .lo = hi - y + lo };
}

/// `special_case`: `scale (1 + tmp)` where `scale`'s exponent in `sbits`
/// may have overflowed; `ki`'s sign says which way.
fn specialCase(tmp: f64, sbits: u64, ki: u64) f64 {
    if ((ki & 0x80000000) == 0) {
        // k > 0: the exponent overflowed by at most 460
        const scale: f64 = @bitCast(sbits -% (1009 << 52));
        return 0x1p1009 * (scale + scale * tmp);
    }
    // k < 0: care in the subnormal range
    const scale: f64 = @bitCast(sbits +% (1022 << 52));
    const y = scale + scale * tmp;
    return 0x1p-1022 * y;
}

/// `exp_inline`: `±exp(x + xtail)` for `|xtail| < 2^-8/N`, `|xtail| ≤ |x|`,
/// negative where `sign_bias` is `0x800 << 8`.
pub fn expInline(x: f64, xtail: f64, sign_bias: u64) f64 {
    var abstop = top12(x) & 0x7ff;
    if ((abstop -% small_exp) >= thres_exp) {
        // tiny x: 1, no spurious underflow
        if ((abstop -% small_exp) >= 0x80000000) return if (sign_bias != 0) -1.0 else 1.0;
        if (abstop >= top12(1024.0)) {
            const r: f64 = if ((bits(x) >> 63) != 0) 0.0 else std.math.inf(f64);
            return if (sign_bias != 0) -r else r;
        }
        // large x: `specialCase` below
        abstop = 0;
    }
    // x = k ln2/N + r, r in [-ln2/2N, ln2/2N]
    const z = inv_ln2_n * x;
    const kd = @round(z);
    const ki: u64 = @bitCast(@as(i64, @intFromFloat(kd)));
    var r = x - kd * ln2_hi_n - kd * ln2_lo_n;
    r += xtail;
    // 2^(k/N) ~= scale
    const top = (ki +% sign_bias) << (52 - exp_table.bits);
    const sbits = exp_table.data[@as(u8, @truncate(ki))] +% top;
    const r2 = r * r;
    const tmp = r + r2 * cs[0] + r * r2 * (cs[1] + r * cs[2]);
    if (abstop == 0) return specialCase(tmp, sbits, ki);
    const scale: f64 = @bitCast(sbits);
    return scale + scale * tmp;
}
