//! `sin` and `cos`'s fast path, ported from Arm optimized-routines (commit
//! 18338174, MIT): `math/aarch64/advsimd/la/sin.c`, `cos.c` (`f64`) and
//! `sinf.c`, `cosf.c` (`f32`), over `@Vector` in place of NEON: `x` less a
//! multiple of `π`, then `sin`'s polynomial on `[-π/2, π/2]`.

const util = @import("util.zig");

const madd = util.madd;
const splat = util.splat;

/// The constants of `T`'s fast path.
pub fn Const(comptime T: type) type {
    return switch (T) {
        f64 => struct {
            const c0 = -0x1.555555555547bp-3;
            const c1 = 0x1.1111111108a4dp-7;
            const c2 = -0x1.a01a019936f27p-13;
            const c3 = 0x1.71de37a97d93ep-19;
            const c4 = -0x1.ae633919987c6p-26;
            const c5 = 0x1.60e277ae07cecp-33;
            const c6 = -0x1.9e9540300a1p-41;
            pub const inv_pi = 0x1.45f306dc9c883p-2;
            const pi_1 = 0x1.921fb54442d18p+1;
            const pi_2 = 0x1.1a62633145c06p-53;
            const pi_3 = 0x1.c1cd129024e09p-106;
            /// From here up: the large-argument path.
            pub const range = 0x1p23;
        },
        f32 => struct {
            const c0 = -0x1.55554ep-3;
            const c1 = 0x1.110f22p-7;
            const c2 = -0x1.9f7cd6p-13;
            const c3 = 0x1.5e6364p-19;
            pub const inv_pi = 0x1.45f306p-2;
            const pi_1 = 0x1.921fb6p+1;
            const pi_2 = -0x1.777a5cp-24;
            const pi_3 = -0x1.ee59dap-49;
            /// From here up: the large-argument path.
            pub const range = 0x1p20;
        },
        else => unreachable,
    };
}

/// `±sin(x - m π)`, negated where the integer `n` is odd: `sin x` with `m =
/// n`, `cos x` with `m = n - 1/2`. `n` past the conversion's range (from
/// large arguments or NaN, which take other paths) counts as even.
pub fn sinPi(comptime L: comptime_int, comptime T: type, x: @Vector(L, T), n: @Vector(L, T), m: @Vector(L, T)) @Vector(L, T) {
    const V = @Vector(L, T);
    const U = @Vector(L, @Int(.unsigned, @bitSizeOf(T)));
    const I = @Int(.signed, @bitSizeOf(T));
    const k = Const(T);
    const bound: T = @floatFromInt(1 << (@bitSizeOf(T) - 2));
    const ni: @Vector(L, I) = @intFromFloat(@select(T, @abs(n) < splat(V, bound), n, splat(V, 0)));
    const odd = @as(U, @bitCast(ni)) << @splat(@bitSizeOf(T) - 1);
    var r = madd(-m, splat(V, k.pi_1), x);
    r = madd(-m, splat(V, k.pi_2), r);
    r = madd(-m, splat(V, k.pi_3), r);
    const r2 = r * r;
    const r3 = r2 * r;
    const y = switch (T) {
        f64 => y: {
            const r4 = r2 * r2;
            const p01 = madd(r2, splat(V, k.c1), splat(V, k.c0));
            const p23 = madd(r2, splat(V, k.c3), splat(V, k.c2));
            const p45 = madd(r2, splat(V, k.c5), splat(V, k.c4));
            const p46 = madd(r4, splat(V, k.c6), p45);
            const p26 = madd(r4, p46, p23);
            break :y madd(r3, madd(r4, p26, p01), r);
        },
        f32 => y: {
            var p = madd(r2, splat(V, k.c3), splat(V, k.c2));
            p = madd(r2, p, splat(V, k.c1));
            p = madd(r2, p, splat(V, k.c0));
            break :y madd(r3, p, r);
        },
        else => unreachable,
    };
    return @bitCast(@as(U, @bitCast(y)) ^ odd);
}
