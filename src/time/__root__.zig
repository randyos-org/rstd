//! Time scales and the Gregorian calendar as seconds past J2000 (j2ks): UTC
//! (without leap seconds), TAI, TT, ET (TDB by the SPICE `DELTET` model), GPS,
//! UT1, and Unix time, after SPICE `TPARSE` and `TTRANS` (NAIF N0067). The
//! leapseconds kernel values come in an `Lsk`; `Lsk.naif0012` is the built-in
//! one. Each file holds one part; their names are re-exported here.

pub const julian = @import("julian.zig");
pub const gregorian = @import("gregorian.zig");
pub const leaps = @import("leaps.zig");
pub const dhms = @import("dhms.zig");
pub const base_convert = @import("base_convert.zig");
pub const gpst = @import("gpst.zig");
pub const now = @import("now.zig");
pub const string = @import("string.zig");
pub const fmt = @import("fmt.zig");
pub const rate = @import("rate.zig");
pub const timezone = @import("timezone.zig");
pub const tz = @import("tz/__root__.zig");
const units = @import("rstd").units;

pub const day2sec = units.day2sec;
pub const hr2sec = units.hr2sec;
pub const min2sec = units.min2sec;
pub const sec2day = units.sec2day;
pub const sec2hr = units.sec2hr;
pub const sec2min = units.sec2min;
pub const week2day = units.week2day;
pub const hr2min = units.hr2min;
pub const day2min = units.day2min;
pub const day2hr = units.day2hr;
pub const cy2y = units.cy2y;

pub const jy2day = julian.jy2day;
pub const cy2day = julian.cy2day;
pub const jd_j2k = julian.jd_j2k;
pub const gsfc_mjd_epoch_jd = julian.gsfc_mjd_epoch_jd;
pub const usno_mjd_epoch_jd = julian.usno_mjd_epoch_jd;
pub const m50_epoch_tai_ymdhms = julian.m50_epoch_tai_ymdhms;
pub const toJplMjd = julian.toJplMjd;
pub const toUsnoMjd = julian.toUsnoMjd;
pub const toGsfcMjd = julian.toGsfcMjd;

pub const greg_cycle_years = gregorian.greg_cycle_years;
pub const days_in_month = gregorian.days_in_month;
pub const weekday_chars = gregorian.weekday_chars;
pub const Month = gregorian.Month;
pub const Weekday = gregorian.Weekday;
pub const yearIsDivisible = gregorian.yearIsDivisible;
pub const isLeapYear = gregorian.isLeapYear;
pub const ymdhmsToJ2ks = gregorian.ymdhmsToJ2ks;
pub const ymdhmsToSec = gregorian.ymdhmsToJ2ks;
pub const dayOfYear = gregorian.dayOfYear;
pub const doy2md = gregorian.doy2md;
pub const daysFromJan1_1adToJan1 = gregorian.daysFromJan1_1adToJan1;
pub const daysPastJan1_1ad = gregorian.daysPastJan1_1ad;
pub const j2ksToYmdhms = gregorian.j2ksToYmdhms;
pub const secToYmdhms = gregorian.j2ksToYmdhms;
pub const j2ksToYDoyHms = gregorian.j2ksToYDoyHms;
pub const secToYDoyHms = gregorian.j2ksToYDoyHms;
pub const isoWeekday = gregorian.isoWeekday;
pub const isoWeekdayOfDaysPastJan1_1ad = gregorian.isoWeekdayOfDaysPastJan1_1ad;
pub const Ymdhms = gregorian.Ymdhms;
pub const YDoyHms = gregorian.YDoyHms;

pub const getLeapsAtUtcJ2ks = leaps.getLeapsAtUtcJ2ks;
pub const getLeapsAtUtc = leaps.getLeapsAtUtcJ2ks;
pub const getLeapsAtTaiJ2ks = leaps.getLeapsAtTaiJ2ks;
pub const getLeapsAtTai = leaps.getLeapsAtTaiJ2ks;

pub const dhmsToSec = dhms.dhmsToSec;
pub const secToDhms = dhms.secToDhms;
pub const Dhms = dhms.Dhms;

pub const gpst_epoch_tai_j2ks = gpst.gpst_epoch_tai_j2ks;
pub const unix_utc_j2ks = base_convert.unix_utc_j2ks;
pub const Lsk = base_convert.Lsk;
pub const embKepler = base_convert.embKepler;
pub const etJ2ksToTtJ2ks = base_convert.etJ2ksToTtJ2ks;
pub const etToTt = base_convert.etJ2ksToTtJ2ks;
pub const utcJ2ksToEtJ2ks = base_convert.utcJ2ksToEtJ2ks;
pub const utcToEt = base_convert.utcJ2ksToEtJ2ks;
pub const etJ2ksToUtcJ2ks = base_convert.etJ2ksToUtcJ2ks;
pub const etToUtc = base_convert.etJ2ksToUtcJ2ks;
pub const etJ2ksToUt1J2ks = base_convert.etJ2ksToUt1J2ks;
pub const etToUt1 = base_convert.etJ2ksToUt1J2ks;
pub const ttJ2ksToEtJ2ks = base_convert.ttJ2ksToEtJ2ks;
pub const ttToEt = base_convert.ttJ2ksToEtJ2ks;
pub const taiJ2ksToTtJ2ks = base_convert.taiJ2ksToTtJ2ks;
pub const taiToTt = base_convert.taiJ2ksToTtJ2ks;
pub const ttJ2ksToTaiJ2ks = base_convert.ttJ2ksToTaiJ2ks;
pub const ttToTai = base_convert.ttJ2ksToTaiJ2ks;
pub const taiJ2ksToUtcJ2ks = base_convert.taiJ2ksToUtcJ2ks;
pub const taiToUtc = base_convert.taiJ2ksToUtcJ2ks;
pub const utcJ2ksToUt1J2ks = base_convert.utcJ2ksToUt1J2ks;
pub const utcToUt1 = base_convert.utcJ2ksToUt1J2ks;
pub const taiJ2ksToGpst = gpst.taiJ2ksToGpst;
pub const taiToGpst = gpst.taiJ2ksToGpst;
pub const gpstToTaiJ2ks = gpst.gpstToTaiJ2ks;
pub const gpstToTai = gpst.gpstToTaiJ2ks;
pub const utcJ2ksToGpst = gpst.utcJ2ksToGpst;
pub const utcToGpst = gpst.utcJ2ksToGpst;
pub const gpstToUtcJ2ks = gpst.gpstToUtcJ2ks;
pub const gpstToUtc = gpst.gpstToUtcJ2ks;
pub const legacy_weeks = gpst.legacy_weeks;
pub const cnav_weeks = gpst.cnav_weeks;
pub const legacy_rollovers = gpst.legacy_rollovers;
pub const WeekLimit = gpst.WeekLimit;
pub const WeekError = gpst.WeekError;
pub const Wdhms = gpst.Wdhms;
pub const gpstToWdhms = gpst.gpstToWdhms;
pub const withRolloverNear = gpst.withRolloverNear;
pub const wdhmsToGpst = gpst.wdhmsToGpst;
pub const taiJ2ksToWdhms = gpst.taiJ2ksToWdhms;
pub const wdhmsToTaiJ2ks = gpst.wdhmsToTaiJ2ks;
pub const utcJ2ksToWdhms = gpst.utcJ2ksToWdhms;
pub const wdhmsToUtcJ2ks = gpst.wdhmsToUtcJ2ks;
pub const ut1J2ksToUtcJ2ks = base_convert.ut1J2ksToUtcJ2ks;
pub const ut1ToUtc = base_convert.ut1J2ksToUtcJ2ks;
pub const utcJ2ksToTaiJ2ks = base_convert.utcJ2ksToTaiJ2ks;
pub const utcToTai = base_convert.utcJ2ksToTaiJ2ks;
pub const unixToUtcJ2ks = base_convert.unixToUtcJ2ks;
pub const unixToUtc = base_convert.unixToUtcJ2ks;
pub const utcJ2ksToUnix = base_convert.utcJ2ksToUnix;
pub const utcToUnix = base_convert.utcJ2ksToUnix;

pub const nowUnixSec = now.nowUnixSec;
pub const nowUtcJ2ks = now.nowUtcJ2ks;
pub const nowUtcSec = now.nowUtcJ2ks;
pub const nowTaiJ2ks = now.nowTaiJ2ks;
pub const nowTaiSec = now.nowTaiJ2ks;

pub const formatNumber = string.formatNumber;
pub const hmsToStr = string.hmsToStr;
pub const dhmsToMetStr = string.dhmsToMetStr;
pub const ymdhmsToIso = string.ymdhmsToIso;
pub const yDoyHmsToStr = string.yDoyHmsToStr;
pub const secToDhmsStr = string.secToDhmsStr;
pub const j2ksToYmdhmsStr = string.j2ksToYmdhmsStr;
pub const secToYmdhmsStr = string.j2ksToYmdhmsStr;
pub const j2ksToYDoyHmsStr = string.j2ksToYDoyHmsStr;
pub const secToYDoyHmsStr = string.j2ksToYDoyHmsStr;

pub const TimeFormat = fmt.TimeFormat;
pub const TimeFormatter = fmt.TimeFormatter;

pub const BaseClockRate = rate.BaseClockRate;
pub const taiJ2ksToRate = rate.taiJ2ksToRate;
pub const taiToRate = rate.taiJ2ksToRate;

pub const USTimeZone = timezone.USTimeZone;
pub const UsZones = timezone.UsZones;
pub const UsZonesError = timezone.UsZonesError;
pub const useZoneDatabase = timezone.useZoneDatabase;
pub const utcJ2ksToEasternJ2ks = timezone.utcJ2ksToEasternJ2ks;
pub const utcToEastern = timezone.utcJ2ksToEasternJ2ks;
pub const utcJ2ksToCentralJ2ks = timezone.utcJ2ksToCentralJ2ks;
pub const utcToCentral = timezone.utcJ2ksToCentralJ2ks;
pub const utcJ2ksToMountainJ2ks = timezone.utcJ2ksToMountainJ2ks;
pub const utcToMountain = timezone.utcJ2ksToMountainJ2ks;
pub const utcJ2ksToPacificJ2ks = timezone.utcJ2ksToPacificJ2ks;
pub const utcToPacific = timezone.utcJ2ksToPacificJ2ks;
pub const easternJ2ksToUtcJ2ks = timezone.easternJ2ksToUtcJ2ks;
pub const easternToUtc = timezone.easternJ2ksToUtcJ2ks;
pub const centralJ2ksToUtcJ2ks = timezone.centralJ2ksToUtcJ2ks;
pub const centralToUtc = timezone.centralJ2ksToUtcJ2ks;
pub const mountainJ2ksToUtcJ2ks = timezone.mountainJ2ksToUtcJ2ks;
pub const mountainToUtc = timezone.mountainJ2ksToUtcJ2ks;
pub const pacificJ2ksToUtcJ2ks = timezone.pacificJ2ksToUtcJ2ks;
pub const pacificToUtc = timezone.pacificJ2ksToUtcJ2ks;
pub const unixToCentralJ2ks = timezone.unixToCentralJ2ks;
pub const unixToCentral = timezone.unixToCentralJ2ks;

test {
    _ = julian;
    _ = gregorian;
    _ = leaps;
    _ = dhms;
    _ = base_convert;
    _ = gpst;
    _ = now;
    _ = string;
    _ = fmt;
    _ = rate;
    _ = timezone;
    _ = tz;
}
