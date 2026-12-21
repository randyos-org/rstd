//! `log₂ x` as a vector polynomial, ported from Arm optimized-routines
//! (commit 18338174, MIT): `math/aarch64/advsimd/la/log2.c` (`f64`) and
//! `la/log2f.c` (`f32`), over `@Vector` in place of NEON, through
//! `log_core.zig`. Within the source's `TEST_ULP` plus rounding: 2.59 ulp
//! (`f64`), 2.49 (`f32`).

const util = @import("util.zig");
const core = @import("log_core.zig");
const table = @import("log2_table.zig");

const madd = util.madd;
const splat = util.splat;

/// `log2` as `map.each` takes it.
pub fn Log2(comptime T: type) type {
    return util.Unary(T, log2);
}

/// `log₂ x` in every lane of `x`.
pub fn log2(comptime L: comptime_int, comptime T: type, x: @Vector(L, T)) @Vector(L, T) {
    return switch (T) {
        f32 => core.log32(L, x, log2_32),
        f64 => core.log64(L, x, base64),
        else => @compileError("rstd.math.kernels.elementwise.log2With: f32 and f64 only"),
    };
}

const base64: core.Base64 = .{
    .table = &table.data,
    .c = .{ -0x1.71547652b8300p-1, 0x1.ec709dc340953p-2, -0x1.71547651c8f35p-2, 0x1.2777ebe12dda5p-2, -0x1.ec738d616fe26p-3 },
    .hi = .two,
};

/// `log₂(1 + r) / r` on `[-1/3, 1/3]`.
const c32 = [9]f32{ 0x1.715476p0, -0x1.715458p-1, 0x1.ec701cp-2, -0x1.7171a4p-2, 0x1.27a0b8p-2, -0x1.e5143ep-3, 0x1.9d8ecap-3, -0x1.c675bp-3, 0x1.9e495p-3 };

/// `log₂ x = n + r P(r)`.
inline fn log2_32(comptime L: comptime_int, a: core.Reduced32(L)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const r = a.r;
    const r2 = r * r;
    const c01 = madd(r, splat(V, c32[1]), splat(V, c32[0]));
    const c23 = madd(r, splat(V, c32[3]), splat(V, c32[2]));
    const c45 = madd(r, splat(V, c32[5]), splat(V, c32[4]));
    const c67 = madd(r, splat(V, c32[7]), splat(V, c32[6]));
    var p = madd(r2, splat(V, c32[8]), c67);
    p = madd(r2, p, c45);
    p = madd(r2, p, c23);
    p = madd(r2, p, c01);
    return madd(p, r, a.n);
}
