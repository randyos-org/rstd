//! `(asin √z − √z) / (z √z)` as polynomials in `z`, shared by `asin` and
//! `acos`: the coefficients of Arm optimized-routines' (commit 18338174,
//! MIT) `math/aarch64/advsimd/la/asin.c`, `acos.c` (`f64`, on
//! `[0x1p-106, 0x1p-2]`) and `asinf.c`, `acosf.c` (`f32`, on
//! `[0x1p-24, 0x1p-2]`).

pub const c64 = [12]f64{
    0x1.555555555554ep-3, 0x1.3333333337233p-4,  0x1.6db6db67f6d9fp-5,
    0x1.f1c71fbd29fbbp-6, 0x1.6e8b264d467d6p-6,  0x1.1c5997c357e9dp-6,
    0x1.c86a22cd9389dp-7, 0x1.856073c22ebbep-7,  0x1.fd1151acb6bedp-8,
    0x1.087182f799c1dp-6, -0x1.6602748120927p-7, 0x1.cfa0dd1f9478p-6,
};

pub const c32 = [5]f32{ 0x1.55555ep-3, 0x1.33261ap-4, 0x1.70d7dcp-5, 0x1.b059dp-6, 0x1.3af7d8p-5 };

pub const pi_over_2 = 0x1.921fb54442d18p+0;
pub const pi = 0x1.921fb54442d18p+1;
