//! `xʸ` as a vector polynomial, ported from Arm optimized-routines (commit
//! 18338174, MIT): `math/aarch64/advsimd/la/pow.c` and `v_pow_inline.h`
//! (`f64`: a double-double `log`, then `exp`), `la/powf.c` (`f32`,
//! `powf.zig`), over `@Vector` in place of NEON. Lanes the source sends to
//! the scalar `pow` (`x ≤ 0`, an infinite or NaN input) and to the scalar
//! `exp` (`|y log x|` past 512 or under `2^-54`) take those alone
//! (`pow_scalar.zig`), where the source takes every lane there, so each
//! lane's bits are its own. Within the source's `TEST_ULP` plus rounding:
//! 1.05 ulp (`f64`), 2.58 (`f32`).

const util = @import("util.zig");
const log_table = @import("pow_log_table.zig");
const exp_table = @import("pow_exp_table.zig");
const pow_scalar = @import("pow_scalar.zig");
const powf = @import("powf.zig");

const madd = util.madd;
const splat = util.splat;

/// `pow` as `map.eachPair` takes it.
pub fn Pow(comptime T: type) type {
    return util.Binary(T, pow);
}

/// `xᵇ` for one `b`, as `map.each` takes it: `pow`'s bits.
pub fn PowScalar(comptime T: type) type {
    return struct {
        b: T,

        pub fn vector(s: @This(), comptime L: comptime_int, x: @Vector(L, T)) @Vector(L, T) {
            return pow(L, T, x, splat(@Vector(L, T), s.b));
        }

        pub fn one(s: @This(), x: T) T {
            return (Pow(T){}).one(x, s.b);
        }
    };
}

/// `xʸ` in every lane.
pub fn pow(comptime L: comptime_int, comptime T: type, x: @Vector(L, T), y: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => powf.pow32(L, x, y),
        f64 => pow64(L, x, y),
        else => @compileError("rstd.math.kernels.elementwise.powWith: f32 and f64 only"),
    };
}

const k64 = struct {
    const inf = 0x7ff0000000000000;
    const subnormal_bound = 0x1p-1022;
    const subnormal_scale = 0x1p52;
    const subnormal_bias = 52 << 52;
    const off = pow_scalar.off;
    const mask = 0xfff << 52;
    // `v_pow_log_data.c`'s, scaled as the evaluation is
    const log_c0 = 0x1.555555555556p-2 * -2.0;
    const log_c1 = -0x1.0000000000006p-2 * -2.0;
    const log_c2 = 0x1.999999959554ep-3 * 4.0;
    const log_c3 = -0x1.555555529a47ap-3 * 4.0;
    const log_c4 = 0x1.2495b9b4845e9p-3 * -8.0;
    const log_c5 = -0x1.0002b8b263fc3p-3 * -8.0;
    const ln2_hi = pow_scalar.ln2_hi;
    const ln2_lo = pow_scalar.ln2_lo;
    const exp_c0 = 0x1.fffffffffffd4p-2;
    const exp_c1 = 0x1.5555571d6ef9p-3;
    const exp_c2 = 0x1.5555576a5adcep-5;
    /// `|x|`'s bits less `0x1p-54`'s at or past `512.0`'s less those: the
    /// scalar `exp`.
    const small_exp = 0x3c90000000000000;
    const thres_exp = 0x03f0000000000000;
    const inv_ln2_n = pow_scalar.inv_ln2_n;
    const ln2_hi_n = pow_scalar.ln2_hi_n;
    const ln2_lo_n = pow_scalar.ln2_lo_n;
};

fn pow64(comptime L: comptime_int, x: @Vector(L, f64), y: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = k64;
    const ix: U = @bitCast(x);
    const iy: U = @bitCast(y);
    // x <= 0 (by its bits, so -0 and negative NaNs too), an infinity or a NaN
    const scalar = (@as(@Vector(L, i64), @bitCast(ix)) <= splat(@Vector(L, i64), 0)) |
        ((ix & splat(U, k.inf)) >= splat(U, k.inf)) |
        ((iy & splat(U, k.inf)) >= splat(U, k.inf));
    // the scalar lanes' inputs at 1, so their vector arithmetic stays defined
    var a = @select(f64, scalar, splat(V, 1), x);
    const b = @select(f64, scalar, splat(V, 1), y);
    // subnormal x, normalized: its exponent negative
    const subnormal = @abs(a) < splat(V, k.subnormal_bound);
    if (util.any(subnormal)) {
        const norm = @as(U, @bitCast(@abs(a * splat(V, k.subnormal_scale)))) -% splat(U, k.subnormal_bias);
        a = @select(f64, subnormal, @as(V, @bitCast(norm)), a);
    }
    var out = powInline(L, a, b);
    if (!util.any(scalar)) return out;
    inline for (0..L) |i| {
        if (scalar[i]) out[i] = pow_scalar.special(x[i], y[i]);
    }
    return out;
}

/// `v_pow_inline`: `exp(y log x)` for positive normal `x`, `log x` in two
/// parts.
inline fn powInline(comptime L: comptime_int, x: @Vector(L, f64), y: @Vector(L, f64)) @Vector(L, f64) {
    const l = logInline(L, @bitCast(x));
    const ehi = y * l.hi;
    const emi = madd(-y, l.hi, ehi);
    const neg_elo = madd(-y, l.lo, emi);
    return expInline(L, ehi, neg_elo);
}

fn Log(comptime L: comptime_int) type {
    return struct { hi: @Vector(L, f64), lo: @Vector(L, f64) };
}

/// `v_log_inline`: `log x = hi + lo`, `lo` about 15 more bits, for `x`'s bits
/// `ix`.
inline fn logInline(comptime L: comptime_int, ix: @Vector(L, u64)) Log(L) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = k64;
    // x = 2^e z, z in [off, 2 off) exact, in one of the table's subintervals
    const tmp = ix -% splat(U, k.off);
    const e = @as(@Vector(L, i64), @bitCast(tmp)) >> @splat(52);
    const z: V = @bitCast(ix -% (tmp & splat(U, k.mask)));
    const kd: V = @floatFromInt(e);
    var invc: V = undefined;
    var logc: V = undefined;
    var logctail: V = undefined;
    inline for (0..L) |i| {
        const t = log_table.data[@as(u7, @truncate(tmp[i] >> (52 - log_table.bits)))];
        invc[i] = t.invc;
        logc[i] = t.logc;
        logctail[i] = t.logctail;
    }
    // log(x) = e ln2 + log(c) + log1p(z/c - 1); z/c - 1 is exact
    const r = madd(z, invc, splat(V, -1));
    const t1 = madd(kd, splat(V, k.ln2_hi), logc);
    const t2 = t1 + r;
    const lo1 = madd(kd, splat(V, k.ln2_lo), logctail);
    const lo2 = (t1 - t2) + r;
    const ar = splat(V, -0.5) * r;
    const ar2 = r * ar;
    const ar3 = r * ar2;
    const hi = t2 + ar2;
    const lo3 = madd(ar, r, -ar2);
    const lo4 = (t2 - hi) + ar2;
    // log1p(r) - r - r^2/2
    const a56 = madd(r, splat(V, k.log_c5), splat(V, k.log_c4));
    const a34 = madd(r, splat(V, k.log_c3), splat(V, k.log_c2));
    const a12 = madd(r, splat(V, k.log_c1), splat(V, k.log_c0));
    var p = madd(ar2, a56, a34);
    p = madd(ar2, p, a12);
    p = ar3 * p;
    const lo = (((lo1 + lo2) + lo3) + lo4) + p;
    const sum = hi + lo;
    return .{ .hi = sum, .lo = (hi - sum) + lo };
}

/// `v_exp_inline`: `exp(x + xtail)` for `|xtail| < 2^-8/N`, given
/// `-xtail`; lanes with `|x|` past 512 or under `2^-54` take the scalar
/// `exp_inline` alone.
inline fn expInline(comptime L: comptime_int, x: @Vector(L, f64), neg_xtail: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = k64;
    const uoflow = (@as(U, @bitCast(@abs(x))) -% splat(U, k.small_exp)) >= splat(U, k.thres_exp);
    const xs = @select(f64, uoflow, splat(V, 0), x);
    // x = k ln2/N + r, r in [-ln2/2N, ln2/2N]: kd to nearest even, ki away
    const z = xs * splat(V, k.inv_ln2_n);
    const kd = (z + splat(V, pow_scalar.shift)) - splat(V, pow_scalar.shift);
    const ki: U = @bitCast(@as(@Vector(L, i64), @intFromFloat(@round(z))));
    var r = madd(-kd, splat(V, k.ln2_hi_n), xs);
    r = madd(-kd, splat(V, k.ln2_lo_n), r);
    r = r - neg_xtail;
    // 2^(k/N) ~= scale
    const top = ki << @splat(52 - exp_table.bits);
    var sbits: U = undefined;
    inline for (0..L) |i| sbits[i] = exp_table.data[@as(u8, @truncate(ki[i]))];
    const scale: V = @bitCast(sbits +% top);
    // exp(x) = 2^(k/N) exp(r) ~= scale + scale (exp(r) - 1)
    const r2 = r * r;
    var tmp = madd(r, splat(V, k.exp_c2), splat(V, k.exp_c1));
    tmp = madd(r, tmp, splat(V, k.exp_c0));
    tmp = madd(r2, tmp, r);
    var out = madd(scale, tmp, scale);
    if (!util.any(uoflow)) return out;
    inline for (0..L) |i| {
        if (uoflow[i]) out[i] = pow_scalar.expInline(x[i], -neg_xtail[i], 0);
    }
    return out;
}
