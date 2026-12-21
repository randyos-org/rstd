//! `ln x` as a vector polynomial, ported from Arm optimized-routines (commit
//! 18338174, MIT): `math/aarch64/advsimd/la/log.c` (`f64`) and `la/logf.c`
//! (`f32`), over `@Vector` in place of NEON. Within the source's `TEST_ULP`
//! plus rounding: 2.17 ulp (`f64`), 3.35 (`f32`).

const std = @import("std");
const util = @import("util.zig");
const table = @import("log_table.zig");

const madd = util.madd;
const splat = util.splat;

/// `log` as `map.each` takes it.
pub fn Log(comptime T: type) type {
    return util.Unary(T, log);
}

/// `ln x` in every lane of `x`.
pub fn log(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => log32(L, x),
        f64 => log64(L, x),
        else => @compileError("rstd.math.kernels.elementwise.logWith: f32 and f64 only"),
    };
}

/// NaN for NaN, negative and `-inf` lanes, `inf` for `inf`, `-inf` for
/// zeros, else `y`: the source's `special_case` tail.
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

const f64_const = struct {
    const off = 0x3fe6900900000000;
    /// `0x1p-1022`'s bits: below them (subnormals, zeros) or past
    /// `0x7ffe000000000000` above them (negatives) `x` takes its square root.
    const lower = 0x0010000000000000;
    const sqrt_bound = 0x7ffe000000000000;
    /// From inf's bits less `lower` up: the special path.
    const special_bound = 0x7fe0000000000000;
    const ln2 = 0x1.62e42fefa39efp-1;
    const c0 = -0x1.ffffffffffff7p-2;
    const c1 = 0x1.55555555170d4p-2;
    const c2 = -0x1.0000000399c27p-2;
    const c3 = 0x1.999b2e90e94cap-3;
    const c4 = -0x1.554e550bd501ep-3;
};

/// `ln x` for `x` of bits `u`, `u_off` those less `off`.
inline fn inline64(comptime L: comptime_int, u: @Vector(L, u64), u_off: @Vector(L, u64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    // x = 2^e z, z in [off, 2 off) exact, in one of the table's subintervals
    const e = @as(@Vector(L, i64), @bitCast(u_off)) >> @splat(52);
    const z: V = @bitCast(u -% (u_off & splat(U, 0xfff0000000000000)));
    var invc: V = undefined;
    var logc: V = undefined;
    inline for (0..L) |i| {
        const t = table.data[@as(u7, @truncate(u_off[i] >> (52 - table.bits)))];
        invc[i] = t.invc;
        logc[i] = t.logc;
    }
    // log(x) = log1p(z/c - 1) + log(c) + e ln2
    const r = madd(z, invc, splat(V, -1));
    const hi = madd(@as(V, @floatFromInt(e)), splat(V, k.ln2), logc + r);
    const r2 = r * r;
    var y = madd(r, splat(V, k.c3), splat(V, k.c2));
    const p = madd(r, splat(V, k.c1), splat(V, k.c0));
    y = madd(r2, splat(V, k.c4), y);
    y = madd(r2, y, p);
    return madd(y, r2, hi);
}

fn log64(comptime L: comptime_int, x: @Vector(L, f64)) @Vector(L, f64) {
    const V = @Vector(L, f64);
    const U = @Vector(L, u64);
    const k = f64_const;
    const u: U = @bitCast(x);
    const u_off = u -% splat(U, k.off);
    const above = u -% splat(U, k.lower);
    if (!util.any(above >= splat(U, k.special_bound))) return inline64(L, u, u_off);
    // log(x) = 2 log(√x) where x is subnormal; the fixes below for the rest
    const root = above >= splat(U, k.sqrt_bound);
    const xs = @select(f64, root, @sqrt(x), x);
    const us: U = @bitCast(xs);
    const y = inline64(L, us, us -% splat(U, k.off));
    return fixSpecial(L, f64, x, @select(f64, root, y * splat(V, 2), y));
}

const f32_const = struct {
    const off = 0x3f2aaaab;
    /// Bits less `0x1p-126`'s from this up: the special path.
    const lower = 0x00800000;
    const special_bound = 0x7f000000;
    const ln2 = 0x1.62e43p-1;
    const c0 = -0x1.3e737cp-3;
    const c1 = 0x1.5a9aa2p-3;
    const c2 = -0x1.4f9934p-3;
    const c3 = 0x1.961348p-3;
    const c4 = -0x1.00187cp-2;
    const c5 = 0x1.555d7cp-2;
    const c6 = -0x1.ffffc8p-2;
};

/// `ln x` for `x = 2^n (1 + r)` of bits `u_off` plus `off`.
inline fn inline32(comptime L: comptime_int, u_off: @Vector(L, u32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    const n: V = @floatFromInt(@as(@Vector(L, i32), @bitCast(u_off)) >> @splat(23));
    const r = @as(V, @bitCast((u_off & splat(U, 0x007fffff)) +% splat(U, k.off))) - splat(V, 1);
    // n ln2 + r + r2 (c6 + r c5 + r2 (c4 + r c3 + r2 (c2 + r c1 + r2 c0)))
    const r2 = r * r;
    var p = madd(r, splat(V, k.c1), splat(V, k.c2));
    var q = madd(r, splat(V, k.c3), splat(V, k.c4));
    var y = madd(r, splat(V, k.c5), splat(V, k.c6));
    p = madd(r2, splat(V, k.c0), p);
    q = madd(p, r2, q);
    y = madd(q, r2, y);
    p = madd(splat(V, k.ln2), n, r);
    return madd(y, r2, p);
}

fn log32(comptime L: comptime_int, x: @Vector(L, f32)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const U = @Vector(L, u32);
    const k = f32_const;
    const u_off = @as(U, @bitCast(x)) -% splat(U, k.off);
    const y = inline32(L, u_off);
    const special = @as(U, @bitCast(x)) -% splat(U, k.lower) >= splat(U, k.special_bound);
    if (!util.any(special)) return y;
    // log(x) = 2 log(√x) for subnormals; the fixes below for the rest
    const ys = inline32(L, @as(U, @bitCast(@sqrt(x))) -% splat(U, k.off)) * splat(V, 2);
    return @select(f32, special, fixSpecial(L, f32, x, ys), y);
}
