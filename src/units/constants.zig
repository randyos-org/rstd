//! The numbers the units are built on: time spans, the imperial units, the
//! astronomical unit and the parsec, angles, and physical constants.

const std = @import("std");
const rstd = @import("rstd");
const Uval = rstd.units.Uval;

pub const jy2day = rstd.time.jy2day;
pub const day2sec = 86400;
pub const hr2sec = 3600;
pub const min2sec = 60;
pub const sec2day = 1.0 / day2sec;
pub const sec2hr = 1.0 / hr2sec;
pub const sec2min = 1.0 / min2sec;
pub const hr2min = 60;
pub const day2min = 1440;
pub const day2hr = 24;
pub const week2day = 7;
pub const cy2y = 100; //century

pub const _lbm2kg = 0.45359237;
// pound-force --> newton
pub const _lbf2n = 4.4482216152605;
// foot --> meter
pub const _ft2m = 0.3048;
// slug --> kilogram [1 slug = 1 lbf * sec^2 / ft] {appx 14.5939029372064}
pub const _slug2kg = _lbf2n / _ft2m;

// from Wikipedia
pub const _au2m = 149597870700; // 2012 IAU definition

pub const _rad2deg = 180.0 / std.math.pi;
pub const _rad2as = 3600.0 * _rad2deg;
/// Astronomical units per parsec: the distance at which 1 au subtends 1
/// arcsecond, exactly 648000/pi au (IAU 2015 Resolution B2).
pub const _pc2au = _rad2as; // arcsec per radian

// IERS Conventions 2010 (Tech Note 36), Table 1.1
pub const _lightspeed = 299792458; // m/s
pub const _cavendish_g = 6.67428e-20; // km^3/kg/s^2 (converted)

pub const clight = Uval.init(@as(f64, _lightspeed) / 1000.0, .{ .dd = 1, .td = -1, .du = .km, .tu = .s });
pub const G = Uval.init(_cavendish_g, .{ .du = .km, .dd = 3, .tu = .s, .td = -2, .mu = .kg, .md = -1 });
pub const g0 = Uval.init(9.80665, .{ .dd = 1, .td = -2, .du = .m, .tu = .s });
