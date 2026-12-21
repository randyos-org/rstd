//! `ln x` as a vector polynomial, ported from Arm optimized-routines (commit
//! 18338174, MIT): `math/aarch64/advsimd/la/log.c` (`f64`) and `la/logf.c`
//! (`f32`), over `@Vector` in place of NEON, through `log_core.zig`.
//! Within the source's `TEST_ULP` plus rounding: 2.17 ulp (`f64`), 3.35
//! (`f32`).

const util = @import("util.zig");
const core = @import("log_core.zig");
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
        f32 => core.log32(L, x, log32),
        f64 => core.log64(L, x, base64),
        else => @compileError("rstd.math.kernels.elementwise.logWith: f32 and f64 only"),
    };
}

pub const base64: core.Base64 = .{
    .table = &table.data,
    .c = .{ -0x1.ffffffffffff7p-2, 0x1.55555555170d4p-2, -0x1.0000000399c27p-2, 0x1.999b2e90e94cap-3, -0x1.554e550bd501ep-3 },
    .hi = .e,
};

const f32_const = struct {
    const ln2 = 0x1.62e43p-1;
    const c0 = -0x1.3e737cp-3;
    const c1 = 0x1.5a9aa2p-3;
    const c2 = -0x1.4f9934p-3;
    const c3 = 0x1.961348p-3;
    const c4 = -0x1.00187cp-2;
    const c5 = 0x1.555d7cp-2;
    const c6 = -0x1.ffffc8p-2;
};

/// `ln x = n ln2 + log1p(r)`.
inline fn log32(comptime L: comptime_int, a: core.Reduced32(L)) @Vector(L, f32) {
    const V = @Vector(L, f32);
    const k = f32_const;
    const r = a.r;
    // n ln2 + r + r2 (c6 + r c5 + r2 (c4 + r c3 + r2 (c2 + r c1 + r2 c0)))
    const r2 = r * r;
    var p = madd(r, splat(V, k.c1), splat(V, k.c2));
    var q = madd(r, splat(V, k.c3), splat(V, k.c4));
    var y = madd(r, splat(V, k.c5), splat(V, k.c6));
    p = madd(r2, splat(V, k.c0), p);
    q = madd(p, r2, q);
    y = madd(q, r2, y);
    p = madd(splat(V, k.ln2), a.n, r);
    return madd(y, r2, p);
}
