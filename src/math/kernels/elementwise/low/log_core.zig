//! What the logarithms and `asinh` share, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/log.c`, `log2.c`, `log10.c`
//! (`f64`: one table-driven core in each base) and `logf.c`, `log2f.c`,
//! `log10f.c` (`f32`: the reduction and the special path), over `@Vector`.

const std = @import("std");
const util = @import("util.zig");
const log_table = @import("log_table.zig");

const madd = util.madd;
const splat = util.splat;

/// NaN for NaN, negative and `-inf` lanes, `inf` for `inf`, `-inf` for
/// zeros, else `y`: the sources' `special_case` tail.
fn fixSpecial(comptime L: comptime_int, comptime T: type, x: @Vector(L, T), y: @Vector(L, T)) @Vector(L, T) {
    const V = @Vector(L, T);
    const U = @Vector(L, @Int(.unsigned, @bitSizeOf(T)));
    const inf = std.math.inf(T);
    const zero = x == splat(V, 0);
    // every lane at or past inf's bits: inf, NaN and the negatives
    const infnan = @as(U, @bitCast(x)) >= splat(U, @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(inf)));
    const r = @select(T, infnan, splat(V, std.math.nan(T)), y);
    const s = @select(T, x == splat(V, inf), splat(V, inf), r);
    return @select(T, zero, splat(V, -inf), s);
}

/// A logarithm's `f64` core: its table of `1/c` and `log c`, its
/// polynomial, and how `log c`, `k` and `r` make the high part.
pub const Base64 = struct {
    table: *const [1 << log_table.bits]log_table.Entry,
    c: [5]f64,
    hi: enum { e, two, ten },
};

const f64_const = struct {
    const off = 0x3fe6900900000000;
    /// `0x1p-1022`'s bits: below them (subnormals, zeros) or past
    /// `0x7ffe000000000000` above them (negatives) `x` takes its square root.
    const lower = 0x0010000000000000;
    const sqrt_bound = 0x7ffe000000000000;
    /// From inf's bits less `lower` up: the special path.
    const special_bound = 0x7fe0000000000000;
    const ln2 = 0x1.62e42fefa39efp-1;
    const inv_ln2 = 0x1.71547652b82fep0;
    const inv_ln10 = 0x1.bcb7b1526e50ep-2;
    const log10_2 = 0x1.34413509f79ffp-2;
};

/// `log x` in `b`'s base for `x` of bits `u`, `u_off` those less `off`.
inline fn core64(comptime L: comptime_int, u: @Vector(L, u64), u_off: @Vector(L, u64), comptime b: Base64) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    // x = 2^e z, z in [off, 2 off) exact, in one of the table's subintervals
    const e = @as(@Vector(L, i64), @bitCast(u_off)) >> @splat(52);
    const z: V = @bitCast(u -% (u_off & splat(U, 0xfff0000000000000)));
    var invc: V = undefined;
    var logc: V = undefined;
    inline for (0..L) |i| {
        const t = b.table[@as(u7, @truncate(u_off[i] >> (52 - log_table.bits)))];
        invc[i] = t.invc;
        logc[i] = t.logc;
    }
    // log(x) = log1p(z/c - 1) + log(c) + e log(2), in b's base
    const r = madd(z, invc, splat(V, -1));
    const kd: V = @floatFromInt(e);
    const hi = switch (b.hi) {
        .e => madd(kd, splat(V, k.ln2), logc + r),
        .two => madd(r, splat(V, k.inv_ln2), logc + kd),
        .ten => madd(kd, splat(V, k.log10_2), madd(r, splat(V, k.inv_ln10), logc)),
    };
    const r2 = r * r;
    var y = madd(r, splat(V, b.c[3]), splat(V, b.c[2]));
    const p = madd(r, splat(V, b.c[1]), splat(V, b.c[0]));
    y = madd(r2, splat(V, b.c[4]), y);
    y = madd(r2, y, p);
    return madd(y, r2, hi);
}

/// `log x` in `b`'s base for positive normal `x`: no special cases.
pub inline fn normal64(comptime L: comptime_int, x: @Vector(L, f64), comptime b: Base64) @Vector(L, f64) {
    const u: @Vector(L, u64) = @bitCast(x);
    return core64(L, u, u -% splat(@Vector(L, u64), f64_const.off), b);
}

/// `log x` in `b`'s base in every lane of `x`.
pub fn log64(comptime L: comptime_int, x: @Vector(L, f64), comptime b: Base64) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    const u: U = @bitCast(x);
    const u_off = u -% splat(U, k.off);
    const above = u -% splat(U, k.lower);
    if (!util.any(above >= splat(U, k.special_bound))) return core64(L, u, u_off, b);
    // log(x) = 2 log(√x) where x is subnormal; the fixes below for the rest
    const root = above >= splat(U, k.sqrt_bound);
    const xs = @select(f64, root, @sqrt(x), x);
    const us: U = @bitCast(xs);
    const y = core64(L, us, us -% splat(U, k.off), b);
    return fixSpecial(L, f64, x, @select(f64, root, y * splat(V, 2), y));
}

/// `x = 2^n (1 + r)`, `1 + r` in `[2/3, 4/3)`: `n` and `r` from `u_off`, the
/// bits of `x` less those of 2/3.
pub fn Reduced32(comptime L: comptime_int) type {
    return struct { n: @Vector(L, f32), r: @Vector(L, f32) };
}

const f32_const = struct {
    const off = 0x3f2aaaab;
    /// Bits less `0x1p-126`'s from this up: the special path.
    const lower = 0x00800000;
    const special_bound = 0x7f000000;
};

fn reduce32(comptime L: comptime_int, u_off: @Vector(L, u32)) Reduced32(L) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    return .{
        .n = @floatFromInt(@as(@Vector(L, i32), @bitCast(u_off)) >> @splat(23)),
        .r = @as(V, @bitCast((u_off & splat(U, 0x007fffff)) +% splat(U, f32_const.off))) - splat(V, 1),
    };
}

/// `log x` in every lane of `x` by `core`, which takes `n` and `r`.
pub fn log32(comptime L: comptime_int, x: @Vector(L, f32), comptime core: anytype) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    const y = core(L, reduce32(L, @as(U, @bitCast(x)) -% splat(U, k.off)));
    const special = @as(U, @bitCast(x)) -% splat(U, k.lower) >= splat(U, k.special_bound);
    if (!util.any(special)) return y;
    // log(x) = 2 log(√x) for subnormals; the fixes below for the rest
    const ys = core(L, reduce32(L, @as(U, @bitCast(@sqrt(x))) -% splat(U, k.off))) * splat(V, 2);
    return @select(f32, special, fixSpecial(L, f32, x, ys), y);
}
