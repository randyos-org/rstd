//! Tests of `../gpst.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const expect = @import("expect.zig");

const L = time.Lsk.naif0012;
const week = 7 * 86400;

test "time: GPS seconds of an ET epoch" {
    // an epoch whose GPS seconds once came out wrong
    const tai = time.ttJ2ksToTaiJ2ks(L, time.etJ2ksToTtJ2ks(L, 697978629.185071));
    try std.testing.expectApproxEqAbs(1328741778.0, time.taiJ2ksToGpst(tai), 1e-5);
    try std.testing.expectApproxEqAbs(tai, time.gpstToTaiJ2ks(time.taiJ2ksToGpst(tai)), 0);
}

test "time: the legacy GPS week rollovers so far" {
    // GPS - UTC was 13 s in 1999 and 18 s in 2019
    try expect.expectYmdhms(.{ 1999, 8, 21, 23, 59, 47 }, time.gpstToUtcJ2ks(L, time.legacy_rollovers[0], null), 1e-6);
    try expect.expectYmdhms(.{ 2019, 4, 6, 23, 59, 42 }, time.gpstToUtcJ2ks(L, time.legacy_rollovers[1], null), 1e-6);
}

test "time: GPS weeks by each limit" {
    const gps = time.legacy_rollovers[1] + 3 * 86400 + 5 * 3600 + 61.5;
    const legacy = try time.gpstToWdhms(gps, .legacy, null);
    try std.testing.expectEqual(@as(?i64, 2), legacy.rollover);
    try std.testing.expectEqual(.{ 0, 3, 5, 1, 1.5 }, .{ legacy.week, legacy.day, legacy.hour, legacy.minute, legacy.second });
    const full = try time.gpstToWdhms(gps, .full, null);
    try std.testing.expectEqual(@as(?i64, 0), full.rollover);
    try std.testing.expectEqual(2048, full.week);
    const cnav = try time.gpstToWdhms(gps, .cnav, null);
    try std.testing.expectEqual(@as(?i64, 0), cnav.rollover);
    try std.testing.expectEqual(2048, cnav.week);
    inline for (.{ legacy, full, cnav }) |t| try std.testing.expectEqual(gps, try time.wdhmsToGpst(t));
}

test "time: GPS weeks carry a rounded second, and count back before the epoch" {
    const next = try time.gpstToWdhms(2049.0 * week - 0.0004, .full, 3);
    try std.testing.expectEqual(.{ 2049, 0, 0, 0, 0.0 }, .{ next.week, next.day, next.hour, next.minute, next.second });
    const before = try time.gpstToWdhms(-1.0, .full, null);
    try std.testing.expectEqual(.{ -1, 6, 23, 59, 59.0 }, .{ before.week, before.day, before.hour, before.minute, before.second });
    try std.testing.expectEqual(-1.0, try time.wdhmsToGpst(before));
}

test "time: a GPS week with its rollover or limit not known" {
    const gps = time.legacy_rollovers[1] + 3 * 86400;
    var t = try time.gpstToWdhms(gps, .legacy, null);
    t.rollover = null;
    try std.testing.expectError(error.UnknownRollover, time.wdhmsToGpst(t));
    // nearest the reference time, before the rollover or after it
    inline for (.{ -86400.0, 100 * 86400.0 }) |from| {
        const resolved = try time.withRolloverNear(t, time.legacy_rollovers[1] + from);
        try std.testing.expectEqual(@as(?i64, 2), resolved.rollover);
        try std.testing.expectEqual(gps, try time.wdhmsToGpst(resolved));
    }
    t.limit = .unknown;
    try std.testing.expectError(error.UnknownWeekLimit, time.wdhmsToGpst(t));
    try std.testing.expectError(error.UnknownWeekLimit, time.withRolloverNear(t, gps));
    try std.testing.expectError(error.UnknownWeekLimit, time.gpstToWdhms(gps, .unknown, null));
}

test "time: GPS weeks of a UTC time" {
    // 2024-06-30 began GPS week 2321: legacy week 273 after two rollovers
    const utc = time.ymdhmsToJ2ks(2024, 7, 1, 12, 0, 0);
    const t = try time.utcJ2ksToWdhms(L, utc, null, .legacy, null);
    try std.testing.expectEqual(@as(?i64, 2), t.rollover);
    try std.testing.expectEqual(.{ 273, 1, 12, 0, 18.0 }, .{ t.week, t.day, t.hour, t.minute, t.second });
    try std.testing.expectEqual(utc, try time.wdhmsToUtcJ2ks(L, t, null));
    const tai = time.utcJ2ksToTaiJ2ks(L, utc, null);
    try std.testing.expectEqual(tai, try time.wdhmsToTaiJ2ks(try time.taiJ2ksToWdhms(tai, .legacy, null)));
}

test "time: GPS weeks of a vector of times" {
    const V = @Vector(3, f64);
    const gps: V = .{ -1, time.legacy_rollovers[1] + 3 * 86400 + 61.5, 2049.0 * week - 0.0004 };
    const got = try time.gpstToWdhms(gps, .legacy, 3);
    inline for (0..3) |i| {
        const one = try time.gpstToWdhms(gps[i], .legacy, 3);
        try std.testing.expectEqual(one.rollover, got.rollover.?[i]);
        try std.testing.expectEqual(.{ one.week, one.day, one.hour, one.minute, one.second }, .{ got.week[i], got.day[i], got.hour[i], got.minute[i], got.second[i] });
    }
    const back = try time.wdhmsToGpst(got);
    inline for (0..3) |i| try std.testing.expectApproxEqAbs(gps[i], back[i], 0.0005);
    var unknown = got;
    unknown.rollover = null;
    // each lane nearest its own time, in rollovers -1, 2, and 2
    const resolved = try time.withRolloverNear(unknown, gps);
    try std.testing.expectEqual(got.rollover.?, resolved.rollover.?);
}
