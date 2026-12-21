//! `log₁₀ x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/log10.c` (`f64`) and
//! `la/log10f.c` (`f32`), over `@Vector` in place of NEON, through
//! `log_core.zig`. Within the source's `TEST_ULP` plus rounding: 2.47 ulp
//! (`f64`), 3.31 (`f32`).

const util = @import("util.zig");
const core = @import("log_core.zig");
const table = @import("log10_table.zig");

const madd = util.madd;
const splat = util.splat;

/// `log10` as `map.each` takes it.
pub fn Log10(comptime T: type) type {
    return util.Unary(T, log10);
}

/// `log₁₀ x` in every lane of `x`.
pub fn log10(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => core.log32(L, x, log10_32),
        f64 => core.log64(L, x, base64),
        else => @compileError("rstd.math.kernels.elementwise.log10With: f32 and f64 only"),
    };
}

const base64: core.Base64 = .{
    .table = &table.data,
    .c = .{ -0x1.bcb7b1526e506p-3, 0x1.287a7636be1d1p-3, -0x1.bcb7b158af938p-4, 0x1.63c78734e6d07p-4, -0x1.287461742fee4p-4 },
    .hi = .ten,
};

const f32_const = struct {
    /// `log₁₀(1 + r) / r²` less its first terms, on `[-1/3, 1/3]`.
    const c = [8]f32{ -0x1.bcb79cp-3, 0x1.2879c8p-3, -0x1.bcd472p-4, 0x1.6408f8p-4, -0x1.246f8p-4, 0x1.f0e514p-5, -0x1.0fc92cp-4, 0x1.f5f76ap-5 };
    const ln2 = 0x1.62e43p-1;
    const inv_ln10 = 0x1.bcb7b2p-2;
};

/// `log₁₀ x = (n ln2 + r) / ln10 + r² P(r)`.
inline fn log10_32(comptime L: comptime_int, a: core.Reduced32(L)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const k = f32_const;
    const r = a.r;
    const r2 = r * r;
    const c01 = madd(r, splat(V, k.c[1]), splat(V, k.c[0]));
    const c23 = madd(r, splat(V, k.c[3]), splat(V, k.c[2]));
    const c45 = madd(r, splat(V, k.c[5]), splat(V, k.c[4]));
    const c67 = madd(r, splat(V, k.c[7]), splat(V, k.c[6]));
    var p = madd(r2, c67, c45);
    p = madd(r2, p, c23);
    p = madd(r2, p, c01);
    const y = madd(splat(V, k.ln2), a.n, r) * splat(V, k.inv_ln10);
    return madd(p, r2, y);
}
