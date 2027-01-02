//! Julian dates: the day and century lengths, the J2000 and modified Julian
//! date epochs, and modified Julian dates of j2ks, for a scalar or a
//! `@Vector` of times (`rstd.math.lanes`).

const rstd = @import("rstd");
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const splat = lanes.splat;
const day2sec = rstd.units.day2sec;
const cy2y = rstd.units.cy2y;

pub const jy2day = 365.25;
pub const cy2day = jy2day * cy2y;

// from the FreeFlyer documentation:
// * Julian Date: Jan 1 4713 BCE 12:00:00.000 TAI
pub const jd_j2k = 2451545.0;
// * MJD GSFC: Jan 05 1941 12:00:00.000 TAI
// used by FreeFlyer
pub const gsfc_mjd_epoch_jd = 2430000.0;
// * MJD USNO: Nov 17 1858 00:00:00.000 TAI
// used by SOFA and IERS
pub const usno_mjd_epoch_jd = 2400000.5;
// * MJD 1950 (Besselian Date 1950.0): Dec 31 1949 22:09:46.862 TAI
pub const m50_epoch_tai_ymdhms = [6]f64{ 1949, 12, 31, 22, 9, 46.862 };

pub fn toJplMjd(t_j2ks: anytype) Real(@TypeOf(t_j2ks)) {
    const F = Real(@TypeOf(t_j2ks));
    return @as(F, t_j2ks) / splat(F, day2sec);
}

pub fn toUsnoMjd(t_j2ks: anytype) Real(@TypeOf(t_j2ks)) {
    const F = Real(@TypeOf(t_j2ks));
    return toJplMjd(t_j2ks) + splat(F, jd_j2k - usno_mjd_epoch_jd);
}

pub fn toGsfcMjd(t_j2ks: anytype) Real(@TypeOf(t_j2ks)) {
    const F = Real(@TypeOf(t_j2ks));
    return toJplMjd(t_j2ks) + splat(F, jd_j2k - gsfc_mjd_epoch_jd);
}

test {
    _ = @import("_test/julian.zig");
}
