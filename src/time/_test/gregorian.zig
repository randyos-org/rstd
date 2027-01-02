//! Tests of `../gregorian.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const expect = @import("expect.zig");

test "time: calendar dates round-trip" {
    try std.testing.expectEqual(0.0, time.ymdhmsToJ2ks(2000, 1, 1, 12, 0, 0));
    try expect.expectYmdhms(.{ 2000, 1, 1, 12, 0, 0 }, 0, 0);
    // the start of the Gregorian calendar, JD 2299160.5
    try std.testing.expectEqual(2299160.5, time.jd_j2k + time.ymdhmsToJ2ks(1582, 10, 15, 0, 0, 0) / time.day2sec);
    const dates = [_][6]f64{ .{ 1600, 2, 29, 0, 0, 0 }, .{ 1900, 3, 1, 1, 2, 3.5 }, .{ 1999, 12, 31, 23, 59, 59.25 }, .{ 2024, 2, 29, 12, 30, 0 }, .{ 2100, 12, 31, 6, 0, 30 }, .{ 2400, 12, 31, 0, 0, 1 } };
    for (dates) |d| try expect.expectYmdhms(d, time.ymdhmsToJ2ks(d[0], d[1], d[2], d[3], d[4], d[5]), 1e-6);
    // seconds rounded to digits carry into the minute
    try std.testing.expectEqual(@as(i64, 0), time.j2ksToYmdhms(time.ymdhmsToJ2ks(2007, 4, 5, 12, 59, 59.9996), 3)[4]);
    // a half second rounds forward in time on both sides of J2000
    try std.testing.expectEqual(.{ @as(i64, 2000), @as(i64, 1), @as(i64, 1), @as(i64, 12), @as(i64, 0), 0.0 }, time.j2ksToYmdhms(-0.5, 0));
    try std.testing.expectEqual(.{ @as(i64, 2000), @as(i64, 1), @as(i64, 1), @as(i64, 12), @as(i64, 0), 1.0 }, time.j2ksToYmdhms(0.5, 0));
    try std.testing.expectEqual(.{ @as(i64, 1999), @as(i64, 1), @as(i64, 1), @as(i64, 0), @as(i64, 0), 0.0 }, time.j2ksToYmdhms(time.ymdhmsToJ2ks(1998, 12, 31, 23, 59, 59.5), 0));
}

test "time: an offset from a UTC epoch" {
    const launch = time.ymdhmsToJ2ks(2022, 11, 16, 6, 47, 44.119);
    const event = launch + 7654.321;
    try std.testing.expectApproxEqAbs(721860918.44, event, 1e-6);
    try expect.expectYmdhms(.{ 2022, 11, 16, 8, 55, 18.44 }, event, 1e-6);
}

test "time: leap years and days of the year" {
    try std.testing.expectEqual(@as(i64, 0), time.isLeapYear(1900));
    try std.testing.expectEqual(@as(i64, 1), time.isLeapYear(2000));
    try std.testing.expectEqual(@as(i64, 1), time.isLeapYear(2024));
    try std.testing.expectEqual(@as(i64, 0), time.isLeapYear(2023));
    try std.testing.expectEqual(@as(i64, 60), time.dayOfYear(2024, 2, 29));
    try std.testing.expectEqual(@as(i64, 365), time.dayOfYear(2023, 12, 31));
    for ([_]i64{ 2023, 2024 }) |year| {
        var doy: i64 = 1;
        while (doy <= 365 + time.isLeapYear(year)) : (doy += 1) {
            const month, const day = time.doy2md(year, doy);
            try std.testing.expectEqual(doy, time.dayOfYear(year, month, day));
        }
    }
    try std.testing.expectEqual(@as(i64, 730119), time.daysPastJan1_1ad(2000, 1, 1));
}

test "time: days of the year and weekdays" {
    const j2ks = time.ymdhmsToJ2ks(2024, 2, 29, 12, 30, 15.5);
    try std.testing.expectEqual(.{ @as(i64, 2024), @as(i64, 60), @as(i64, 12), @as(i64, 30), 15.5 }, time.j2ksToYDoyHms(j2ks, null));
    try std.testing.expectEqual(@as(i64, 6), time.isoWeekday(2000, 1, 1));
    try std.testing.expectEqual(@as(i64, 7), time.isoWeekday(2024, 3, 10));
    try std.testing.expectEqual(@as(i64, 1), time.isoWeekday(1, 1, 1));
    try std.testing.expectEqual('S', time.weekday_chars[@intCast(@mod(time.isoWeekday(2000, 1, 1), 7))]);
    try std.testing.expectEqual('N', time.weekday_chars[@intCast(@mod(time.isoWeekday(2024, 3, 10), 7))]);
}

test "time: March of a century year that is not a leap year" {
    // 1900 March 1 is JD 2415079.5: the truncating divisions of TPARSE
    try std.testing.expectEqual(2415079.5, time.jd_j2k + time.ymdhmsToJ2ks(1900, 3, 1, 0, 0, 0) / time.day2sec);
    try std.testing.expectEqual(2488220.5, time.jd_j2k + time.ymdhmsToJ2ks(2100, 6, 1, 0, 0, 0) / time.day2sec);
}

test "time: calendar dates of a vector of times" {
    const V = @Vector(5, f64);
    const I = @Vector(5, i64);
    const t: V = .{ -3.1e9, -0.5, time.ymdhmsToJ2ks(1998, 12, 31, 23, 59, 59.5), 7.3e8 + 0.4996, 2e9 };
    const f = struct {
        fn ymdhms(x: f64) time.Ymdhms(f64) {
            return time.j2ksToYmdhms(x, 3);
        }
        fn ydoyhms(x: f64) time.YDoyHms(f64) {
            return time.j2ksToYDoyHms(x, 0);
        }
    };
    const got = time.j2ksToYmdhms(t, 3);
    try expect.expectLanes(t, got, f.ymdhms);
    try expect.expectLanes(t, time.j2ksToYDoyHms(t, 0), f.ydoyhms);
    // and back, to the rounded seconds
    const y: V = @floatFromInt(got[0]);
    const mo: V = @floatFromInt(got[1]);
    const d: V = @floatFromInt(got[2]);
    const h: V = @floatFromInt(got[3]);
    const m: V = @floatFromInt(got[4]);
    const back = time.ymdhmsToJ2ks(y, mo, d, h, m, got[5]);
    inline for (0..5) |i| try std.testing.expectApproxEqAbs(t[i], back[i], 0.0005);
    const years: I = .{ 1900, 2000, 2023, 2024, 2100 };
    const leap = time.isLeapYear(years);
    inline for (0..5) |i| try std.testing.expectEqual(time.isLeapYear(years[i]), leap[i]);
    const doy: I = .{ 60, 60, 365, 366, 1 };
    const mm, const dd = time.doy2md(years, doy);
    const wd = time.isoWeekday(years, mm, dd);
    inline for (0..5) |i| {
        const m1, const d1 = time.doy2md(years[i], doy[i]);
        try std.testing.expectEqual(.{ m1, d1 }, .{ mm[i], dd[i] });
        try std.testing.expectEqual(time.isoWeekday(years[i], m1, d1), wd[i]);
    }
    try std.testing.expectEqual(doy, time.dayOfYear(years, mm, dd));
}
