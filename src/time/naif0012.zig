//! The values of the NAIF leapseconds kernel `naif0012.tls` (NAIF, 2016 July
//! 14): `DELTET/DELTA_T_A`, `K`, `EB`, `M`, and `DELTA_AT` through the leap
//! second of 2017 January 1, which follow IERS Bulletin C. When the IERS
//! announces a leap second, add its pair to `delta_at` from the next kernel.

const rstd = @import("rstd");
const time = rstd.time;

fn at(year: f64, month: f64) f64 {
    return time.ymdhmsToJ2ks(year, month, 1, 0, 0, 0);
}

pub const delta_t_a = 32.184;
pub const k = 1.657e-3;
pub const eb = 1.671e-2;
pub const m = [2]f64{ 6.239996e0, 1.99096871e-7 };

/// TAI - UTC and the UTC epoch it starts at, in pairs, as the kernel lists them.
pub const delta_at = blk: {
    @setEvalBranchQuota(100_000);
    break :blk [_]f64{
        10, at(1972, 1),
        11, at(1972, 7),
        12, at(1973, 1),
        13, at(1974, 1),
        14, at(1975, 1),
        15, at(1976, 1),
        16, at(1977, 1),
        17, at(1978, 1),
        18, at(1979, 1),
        19, at(1980, 1),
        20, at(1981, 7),
        21, at(1982, 7),
        22, at(1983, 7),
        23, at(1985, 7),
        24, at(1988, 1),
        25, at(1990, 1),
        26, at(1991, 1),
        27, at(1992, 7),
        28, at(1993, 7),
        29, at(1994, 7),
        30, at(1996, 1),
        31, at(1997, 7),
        32, at(1999, 1),
        33, at(2006, 1),
        34, at(2009, 1),
        35, at(2012, 7),
        36, at(2015, 7),
        37, at(2017, 1),
    };
};
