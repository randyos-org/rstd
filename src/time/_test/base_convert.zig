//! Tests of `../base_convert.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const expect = @import("expect.zig");

const L = time.Lsk.naif0012;

test "time: the example of the SOFA Earth attitude cookbook" {
    // 2007 April 5 12:00 UTC, UT1 - UTC = -0.072073685 s (SOFA Tools for Earth
    // Attitude, section 5.1): TT and UT1 as Julian dates
    const utc = time.ymdhmsToJ2ks(2007, 4, 5, 12, 0, 0);
    const et = time.utcJ2ksToEtJ2ks(L, utc);
    const tt = time.etJ2ksToTtJ2ks(L, et);
    try std.testing.expectApproxEqAbs(2454195.5 + 0.500754444444444, time.jd_j2k + tt / time.day2sec, 1e-9);
    const ut1 = time.etJ2ksToUt1J2ks(L, et, -0.072073685);
    try std.testing.expectApproxEqAbs(2454195.5 + 0.499999165813831, time.jd_j2k + ut1 / time.day2sec, 1e-9);
}

test "time: epochs before the first leap second and at J2000" {
    const unix = time.ymdhmsToJ2ks(1970, 1, 1, 0, 0, 0);
    try std.testing.expectEqual(-946728000.0, unix);
    try std.testing.expectEqual(-946727991.0, time.utcJ2ksToTaiJ2ks(L, unix, null));
    const midnight = time.ymdhmsToJ2ks(2000, 1, 1, 0, 0, 0);
    try std.testing.expectEqual(-43200.0, midnight);
    try std.testing.expectEqual(-43168.0, time.utcJ2ksToTaiJ2ks(L, midnight, null));
    try std.testing.expectEqual(630720013.0, time.utcJ2ksToGpst(L, midnight, null));
    try std.testing.expectEqual(32.0, time.utcJ2ksToTaiJ2ks(L, 0, null));
    try std.testing.expectEqual(midnight, time.gpstToUtcJ2ks(L, 630720013.0, null));
}

test "time: Julian dates in UTC and TDB" {
    const utc = expect.jdToJ2ks(2459740.2117662);
    try std.testing.expectApproxEqAbs(8195.21176620014, utc / time.day2sec, 1e-10);
    try expect.expectYmdhms(.{ 2022, 6, 9, 17, 4, 56.59969210624695 }, utc, 1e-4);
    // the same instant as an ET calendar date
    try expect.expectYmdhms(.{ 2022, 6, 9, 17, 6, 5.784388780593872 }, time.utcJ2ksToEtJ2ks(L, utc), 1e-4);
    try std.testing.expectApproxEqAbs(708066296.5996921, expect.jdToJ2ks(2459740.2117662), 1e-4);
    // an ET epoch a quarter day on, seen from the UTC one
    const later = time.etJ2ksToUtcJ2ks(L, expect.jdToJ2ks(2459740.3171691) + 0.125 * time.day2sec);
    try std.testing.expectApproxEqAbs(19837.625853717327, later - utc, 1e-4);
}

test "time: ET and TT Julian dates as UTC" {
    const et = 5.923695729151504e8;
    try expect.expectYmdhms(.{ 2018, 10, 9, 15, 5, 3.7328033447265625 }, time.etJ2ksToUtcJ2ks(L, et), 1e-4);
    const jd_j2ks = expect.jdToJ2ks(2.458401128527422e6);
    try std.testing.expectApproxEqAbs(592369504.7692583, jd_j2ks, 1e-4);
    try std.testing.expectApproxEqAbs(68.14589214324951, et - jd_j2ks, 1e-4);
    try expect.expectYmdhms(.{ 2018, 10, 9, 15, 3, 55.5869113206863403 }, time.etJ2ksToUtcJ2ks(L, jd_j2ks), 1e-4);
    try expect.expectYmdhms(.{ 2018, 10, 9, 15, 3, 55.5852582454681396 }, time.taiJ2ksToUtcJ2ks(L, time.ttJ2ksToTaiJ2ks(L, jd_j2ks), null), 1e-4);
}

test "time: ET and TT round-trip" {
    for ([_]f64{ -3e9, -1e6, 0, 7.3e8, 2e9 }) |t| {
        try std.testing.expectApproxEqAbs(t, time.etJ2ksToTtJ2ks(L, time.ttJ2ksToEtJ2ks(L, t)), 1e-6);
        try std.testing.expectApproxEqAbs(t, time.utcJ2ksToEtJ2ks(L, time.etJ2ksToUtcJ2ks(L, t)), 1e-6);
        try std.testing.expectApproxEqAbs(t, time.ut1J2ksToUtcJ2ks(time.utcJ2ksToUt1J2ks(t, 0.3), 0.3), 0);
    }
}

test "time: ET - TT by the EMB orbit" {
    for ([_]f64{ -1e9, 0, 3.3e8, 1e9 }) |tt| {
        try std.testing.expectEqual(tt + time.embKepler(L, tt), time.ttJ2ksToEtJ2ks(L, tt));
        try std.testing.expectApproxEqAbs(tt, time.etJ2ksToTtJ2ks(L, time.ttJ2ksToEtJ2ks(L, tt)), 1e-9);
        try std.testing.expect(@abs(time.embKepler(L, tt)) <= L.k * 1.0001);
    }
}

test "time: Unix time" {
    try std.testing.expectEqual(946728000.0, time.utcJ2ksToUnix(0));
    try std.testing.expectEqual(1577836800.0, time.utcJ2ksToUnix(time.ymdhmsToJ2ks(2020, 1, 1, 0, 0, 0)));
    try std.testing.expectEqual(0.0, time.unixToUtcJ2ks(time.utcJ2ksToUnix(0)));
}

test "time: time scales of a vector of times" {
    const V = @Vector(4, f64);
    // before the first leap second, on both sides of one, and after the last
    const utc: V = .{ time.ymdhmsToJ2ks(1970, 1, 1, 0, 0, 0), time.ymdhmsToJ2ks(2016, 12, 31, 23, 59, 59), time.ymdhmsToJ2ks(2017, 1, 1, 0, 0, 0), 9e8 };
    const et = time.utcJ2ksToEtJ2ks(L, utc);
    const tai = time.utcJ2ksToTaiJ2ks(L, utc, null);
    const gps = time.utcJ2ksToGpst(L, utc, null);
    const back = time.etJ2ksToUtcJ2ks(L, et);
    const unix = time.utcJ2ksToUnix(utc);
    inline for (0..4) |i| {
        try std.testing.expectEqual(time.utcJ2ksToEtJ2ks(L, utc[i]), et[i]);
        try std.testing.expectEqual(time.utcJ2ksToTaiJ2ks(L, utc[i], null), tai[i]);
        try std.testing.expectEqual(time.utcJ2ksToGpst(L, utc[i], null), gps[i]);
        try std.testing.expectEqual(time.etJ2ksToUtcJ2ks(L, et[i]), back[i]);
        try std.testing.expectEqual(time.utcJ2ksToUnix(utc[i]), unix[i]);
    }
    try std.testing.expectEqual(V{ 9, 36, 37, 37 }, time.getLeapsAtUtcJ2ks(L, utc));
    try std.testing.expectEqual(utc, time.taiJ2ksToUtcJ2ks(L, tai, null));
}
