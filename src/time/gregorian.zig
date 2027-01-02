//! The Gregorian calendar on j2ks, after SPICE `TPARSE` and `TTRANS` (NAIF
//! N0067): calendar dates, days of the year, leap years, and weekdays. Each
//! function takes scalars or `@Vector`s of the same length alike
//! (`rstd.math.lanes`) and returns values of that shape; integer results are
//! `i64` lanes.

const std = @import("std");
const rstd = @import("rstd");
const divmod = rstd.math.divmod;
const floor = rstd.math.floor;
const round = rstd.math.round;
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const splat = lanes.splat;
const ofBool = lanes.ofBool;
const day2sec = rstd.units.day2sec;
const hr2sec = rstd.units.hr2sec;
const min2sec = rstd.units.min2sec;
const cy2y = rstd.units.cy2y;
const hr2min = rstd.units.hr2min;
const week2day = rstd.units.week2day;

pub const days_in_month = [12]i64{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
/// One letter per weekday, from Sunday.
pub const weekday_chars = "NMTWRFS";

/// The months in order.
pub const Month = enum { january, february, march, april, may, june, july, august, september, october, november, december };

/// The weekdays in order, from Sunday.
pub const Weekday = enum { sunday, monday, tuesday, wednesday, thursday, friday, saturday };

pub fn yearIsDivisible(year: anytype, i: i64) lanes.Int(@TypeOf(year)) {
    const I = lanes.Int(@TypeOf(year));
    const y: I = year;
    const ii = splat(I, i);
    const absyear: I = @intCast(@abs(y));
    return @max(splat(I, 0), splat(I, 1) + @divFloor(y, ii) * ii - absyear);
}

/// 1 for a leap year, else 0.
pub fn isLeapYear(year: anytype) lanes.Int(@TypeOf(year)) {
    return (yearIsDivisible(year, 4) - yearIsDivisible(year, 100) + yearIsDivisible(year, 400));
}

/// The j2ks of a calendar date and time; `y`, `mo`, and `d` are rounded to
/// integers.
pub fn ymdhmsToJ2ks(y: anytype, mo: Real(@TypeOf(y)), d: Real(@TypeOf(y)), h: Real(@TypeOf(y)), m: Real(@TypeOf(y)), s: Real(@TypeOf(y))) Real(@TypeOf(y)) {
    const F = Real(@TypeOf(y));
    const I = lanes.I64(F);

    // k is for konstant, a helper to create splatted constants of type I.
    const k = struct {
        fn c(v: i64) I {
            return splat(I, v);
        }
    }.c;

    // this code is derived from the SPICE TPARSE subroutine.
    // assumes the list is ymdhms format.

    // Get the year month and day as integers.
    const year: I = @intFromFloat(round(@as(F, y)));
    const month: I = @intFromFloat(round(mo));
    var day: I = @intFromFloat(round(d));

    // Apply the Muller-Wimberly formula and then tack on the seconds. Its
    // divisions truncate, as in Fortran: (month - 9) / 7 is -1 for January
    // and February and 0 from March on, where a floored division would give
    // -1 through September.
    day = (k(367) * year - @divTrunc(k(7) * (year + @divTrunc(month + k(9), k(12))), k(4)) - @divTrunc(k(3) * (@divTrunc(year + @divTrunc(month - k(9), k(7)), k(100)) + k(1)), k(4)) + @divTrunc(k(275) * month, k(9)) + day - k(730516));

    const dayf: F = @floatFromInt(day);
    var spj2k = (dayf - splat(F, 0.5)) * splat(F, day2sec);
    spj2k += splat(F, hr2sec) * h;
    spj2k += splat(F, min2sec) * m;
    spj2k += s;
    return spj2k;
}

/// The day of the year, from 1.
pub fn dayOfYear(year: anytype, month: lanes.Int(@TypeOf(year)), day: lanes.Int(@TypeOf(year))) lanes.Int(@TypeOf(year)) {
    const I = lanes.Int(@TypeOf(year));
    var x = splat(I, 0);
    for (days_in_month, 0..) |d, i| {
        x += splat(I, d) * ofBool(i64, splat(I, @intCast(i + 1)) < month);
    }
    return x + day + isLeapYear(year) * ofBool(i64, month > splat(I, 2));
}

/// The month and day of a day of the year.
pub fn doy2md(year: anytype, doy: lanes.Int(@TypeOf(year))) struct { lanes.Int(@TypeOf(year)), lanes.Int(@TypeOf(year)) } {
    const I = lanes.Int(@TypeOf(year));
    const isleap = isLeapYear(year);
    var day = doy;
    var month = splat(I, 1);
    var tmp = splat(I, 0);
    for (days_in_month, 0..) |d0, i| {
        const d = splat(I, d0) + isleap * splat(I, @intFromBool(i == 1));
        tmp += d;
        const filt = ofBool(i64, doy > tmp);
        day -= filt * d;
        month += filt;
    }

    return .{ month, day };
}

/// The number of days elapsed since Jan 1, of year 1 A.D., to Jan 1 of
/// `year`.
pub fn daysFromJan1_1adToJan1(year: anytype) lanes.Int(@TypeOf(year)) {
    const I = lanes.Int(@TypeOf(year));
    const y = @as(I, year) - splat(I, 1);
    return splat(I, 365) * y + @divFloor(y, splat(I, 4)) - @divFloor(y, splat(I, 100)) + @divFloor(y, splat(I, 400));
}

pub fn daysPastJan1_1ad(year: anytype, month: lanes.Int(@TypeOf(year)), day: lanes.Int(@TypeOf(year))) lanes.Int(@TypeOf(year)) {
    const I = lanes.Int(@TypeOf(year));
    return daysFromJan1_1adToJan1(year) + dayOfYear(year, month, day) - splat(I, 1);
}

const _j2k_minus_j1 = blk: {
    @setEvalBranchQuota(10_000);
    break :blk daysPastJan1_1ad(2000, 1, 1);
};
pub const greg_cycle_years = 400; // Years per Gregorian cycle
// noink = 146097 days (400 Gregorian years)
// dwiffle = 36524 days (about 100 years)
// shwiel = 1461 days (about 4 years)
//
// Yes, I know 100 years is a century, but often in astronomical fields,
// a century means a Julian century, which is 36525 days.
// A Gregorian "century" is 36524 days UNLESS the year is divisible by 400,
// in which case it's obviously a noink.  So get over yourself and have fun.
// Probably no one will see this code anyways.
const _noink = 365 * greg_cycle_years + 97; // Days per Gregorian cycle of 400 years.
const _dwiffle = 365 * cy2y + 24; // Days per Gregorian century
const _shwiel = 365 * 4 + 1; // Days per Gregorian quadrennial

/// Year, month, day, hour, minute, and second of `j2ks`, the seconds rounded
/// to `sec_digits` decimals when given.
pub fn j2ksToYmdhms(j2ks: anytype, sec_digits: ?u8) Ymdhms(Real(@TypeOf(j2ks))) {
    // this method based on code from SPICE TTRANS
    const F = Real(@TypeOf(j2ks));
    const I = lanes.I64(F);
    const k = struct {
        fn c(v: i64) I {
            return splat(I, v);
        }
    }.c;

    var tmp: F = j2ks;
    const scalar = splat(F, std.math.pow(f64, 10, @floatFromInt(sec_digits orelse 0)));
    // halves round forward in time, before J2000 too
    if (sec_digits != null) tmp = floor(tmp * scalar + splat(F, 0.5));

    tmp, const stmp = divmod(tmp + splat(F, 43200) * scalar, splat(F, min2sec) * scalar);
    const s = stmp / scalar;
    tmp, const m = divmod(tmp, splat(F, hr2min));
    const days_past_j2k, const h = divmod(tmp, splat(F, 24));
    const days_past_j2k_i: I = @intFromFloat(days_past_j2k);
    const days_since_jan1_1ad = days_past_j2k_i + k(_j2k_minus_j1);

    const noinks = @divFloor(days_since_jan1_1ad, k(_noink));
    const days_since_last_noink = @mod(days_since_jan1_1ad, k(_noink));
    const dwiffles = @min(k(3), @divFloor(days_since_last_noink, k(_dwiffle)));

    const days_since_last_dwiffle = days_since_last_noink - dwiffles * k(_dwiffle);
    const shwiels = @min(k(24), @divFloor(days_since_last_dwiffle, k(_shwiel)));

    const days_since_last_shwiel = days_since_last_dwiffle - shwiels * k(_shwiel);
    const net_years = @min(k(3), @divFloor(days_since_last_shwiel, k(365)));

    const doy = days_since_last_shwiel - net_years * k(365) + k(1);
    const year = noinks * k(400) + dwiffles * k(100) + shwiels * k(4) + net_years + k(1);
    const month, const day = doy2md(year, doy);

    return .{ year, month, day, @intFromFloat(h), @intFromFloat(m), s };
}

/// Year, month, day, hour, minute (`i64` lanes), and second of `F` seconds.
pub fn Ymdhms(comptime F: type) type {
    const I = lanes.I64(F);
    return struct { I, I, I, I, I, F };
}

/// Year, day of the year, hour, minute, and second of `j2ks`, the seconds
/// rounded to `sec_digits` decimals when given.
pub fn j2ksToYDoyHms(j2ks: anytype, sec_digits: ?u8) YDoyHms(Real(@TypeOf(j2ks))) {
    const y, const mo, const d, const h, const m, const s = j2ksToYmdhms(j2ks, sec_digits);
    return .{ y, dayOfYear(y, mo, d), h, m, s };
}

/// Year, day of the year, hour, minute (`i64` lanes), and second of `F`
/// seconds.
pub fn YDoyHms(comptime F: type) type {
    const I = lanes.I64(F);
    return struct { I, I, I, I, F };
}

/// The ISO weekday, 1 for Monday to 7 for Sunday.
pub fn isoWeekday(year: anytype, month: lanes.Int(@TypeOf(year)), day: lanes.Int(@TypeOf(year))) lanes.Int(@TypeOf(year)) {
    return isoWeekdayOfDaysPastJan1_1ad(daysPastJan1_1ad(year, month, day));
}

/// ISO weekday, Monday 1 to Sunday 7, of a count of days past Jan 1, 1 A.D.
pub fn isoWeekdayOfDaysPastJan1_1ad(days: anytype) @TypeOf(days) {
    const I = @TypeOf(days);
    // Jan 1, 1 A.D., was a Monday, because of course it was
    return @mod(days, splat(I, week2day)) + splat(I, 1);
}

/// The older names, with `sec` for J2000 seconds.
pub const secToYmdhms = j2ksToYmdhms;
pub const secToYDoyHms = j2ksToYDoyHms;
pub const ymdhmsToSec = ymdhmsToJ2ks;

test {
    _ = @import("_test/gregorian.zig");
}
