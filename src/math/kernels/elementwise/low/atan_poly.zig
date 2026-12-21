//! `(atan z − z) / z³` as a polynomial in `z²` on `[0, 1]`, shared by `atan`
//! and `atan2`: Arm optimized-routines' (commit 18338174, MIT)
//! `math/aarch64/advsimd/la/atan.c`, `atan2.c` (`f64`, degree 19) and
//! `atanf.c`, `atan2f.c` (`f32`, degree 7), in their Estrin order.

const util = @import("util.zig");

const madd = util.madd;
const splat = util.splat;

const c64 = [20]f64{
    -0x1.555555555552ap-2, 0x1.9999999995aebp-3,  -0x1.24924923923f6p-3,  0x1.c71c7184288a2p-4,
    -0x1.745d11fb3d32bp-4, 0x1.3b136a18051b9p-4,  -0x1.110e6d985f496p-4,  0x1.e1bcf7f08801dp-5,
    -0x1.ae644e28058c3p-5, 0x1.82eeb1fed85c6p-5,  -0x1.59d7f901566cbp-5,  0x1.2c982855ab069p-5,
    -0x1.eb49592998177p-6, 0x1.69d8b396e3d38p-6,  -0x1.ca980345c4204p-7,  0x1.dc050eafde0b3p-8,
    -0x1.7ea70755b8eccp-9, 0x1.ba3da3de903e8p-11, -0x1.44a4b059b6f67p-13, 0x1.c4a45029e5a91p-17,
};

const c32 = [8]f32{ -0x1.5554dcp-2, 0x1.9978ecp-3, -0x1.230a94p-3, 0x1.b4debp-4, -0x1.3550dap-4, 0x1.61eebp-5, -0x1.0c17d4p-6, 0x1.7ea694p-9 };

/// `P(z2)` for `atan z ≈ z + z³ P(z²)`.
pub inline fn p(comptime L: comptime_int, comptime T: type, z2: @Vector(L, T)) @Vector(L, T) {
    const z4 = z2 * z2;
    const z8 = z4 * z4;
    if (T == f32) {
        const c = c32;
        const p03 = madd(z4, pair(L, T, z2, c[2], c[3]), pair(L, T, z2, c[0], c[1]));
        const p47 = madd(z4, pair(L, T, z2, c[6], c[7]), pair(L, T, z2, c[4], c[5]));
        return madd(z8, p47, p03);
    }
    const c = c64;
    const z16 = z8 * z8;
    const p03 = madd(z4, pair(L, T, z2, c[2], c[3]), pair(L, T, z2, c[0], c[1]));
    const p47 = madd(z4, pair(L, T, z2, c[6], c[7]), pair(L, T, z2, c[4], c[5]));
    const p07 = madd(z8, p47, p03);
    const p811 = madd(z4, pair(L, T, z2, c[10], c[11]), pair(L, T, z2, c[8], c[9]));
    const p1215 = madd(z4, pair(L, T, z2, c[14], c[15]), pair(L, T, z2, c[12], c[13]));
    const p1619 = madd(z4, pair(L, T, z2, c[18], c[19]), pair(L, T, z2, c[16], c[17]));
    const p815 = madd(z8, p1215, p811);
    const p819 = madd(z16, p1619, p815);
    return madd(p819, z16, p07);
}

/// `a + z2 b`.
inline fn pair(comptime L: comptime_int, comptime T: type, z2: @Vector(L, T), a: T, b: T) @Vector(L, T) {
    return madd(z2, splat(@Vector(L, T), b), splat(@Vector(L, T), a));
}
