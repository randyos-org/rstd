//! The local time of this computer, by the time zone and daylight saving
//! rules that Windows knows.
//!
//! The file times follow the Microsoft pages on the types `FILETIME` and
//! `SYSTEMTIME`, <https://learn.microsoft.com/en-us/windows/win32/api/minwinbase/>.
const std = @import("std");
const win32 = @import("win32").everything;

/// Windows counts file times from the start of this year, in units of 100
/// nanoseconds.
pub const first_year = 1601;
/// The last year its calendar functions know.
pub const last_year = 30827;
pub const ticks_per_second = 1e7;
/// From the start of `first_year` to the start of 1970.
pub const seconds_to_1970 = 11644473600.0;
/// The range of times to ask for: from a day after the start of the first
/// year, so that local time is not before it, to about the start of the last.
pub const first_ticks = std.time.s_per_day * ticks_per_second;
pub const last_ticks = (last_year - first_year) * 365.2425 * std.time.s_per_day * ticks_per_second;

/// Seconds that the local time of this computer is ahead of Universal Time,
/// at a time in seconds since the start of 1970. Uses the daylight saving time
/// rules of that year as far as the system knows them; 0 if unknown.
pub fn offsetAt(seconds: f64) f64 {
    const ticks = (seconds + seconds_to_1970) * ticks_per_second;
    if (!(ticks > first_ticks and ticks < last_ticks)) return standardOffset();
    const universal: win32.FILETIME = .{ .dwLowDateTime = @truncate(@as(u64, @intFromFloat(ticks))), .dwHighDateTime = @intCast(@as(u64, @intFromFloat(ticks)) >> 32) };
    var utc: win32.SYSTEMTIME = undefined;
    var local: win32.SYSTEMTIME = undefined;
    var local_file_time: win32.FILETIME = undefined;
    if (win32.FileTimeToSystemTime(&universal, &utc) == 0) return standardOffset();
    if (win32.SystemTimeToTzSpecificLocalTimeEx(null, &utc, &local) == 0) return standardOffset();
    if (win32.SystemTimeToFileTime(&local, &local_file_time) == 0) return standardOffset();
    // Both are in whole milliseconds, or `local_file_time` is.
    const offset_seconds = (@as(f64, @floatFromInt(ticksOf(local_file_time))) - ticks) / ticks_per_second;
    return @round(offset_seconds / std.time.s_per_min) * std.time.s_per_min;
}

/// In units of 100 nanoseconds.
pub fn ticksOf(time: win32.FILETIME) u64 {
    return @as(u64, time.dwHighDateTime) << 32 | time.dwLowDateTime;
}

fn standardOffset() f64 {
    var zone: win32.TIME_ZONE_INFORMATION = undefined;
    if (win32.GetTimeZoneInformation(&zone) == win32.TIME_ZONE_ID_INVALID) return 0;
    // In minutes that local time is behind Universal Time.
    return -@as(f64, @floatFromInt(zone.Bias + zone.StandardBias)) * std.time.s_per_min;
}

test {
    _ = @import("_test/local_time.zig");
}
