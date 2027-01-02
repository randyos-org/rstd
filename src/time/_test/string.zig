//! Tests of `../string.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

fn expectStr(expected: []const u8, comptime f: anytype, args: anytype) !void {
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try @call(.auto, f, .{&w} ++ args);
    try std.testing.expectEqualStrings(expected, w.buffered());
}

test "time: numbers rounded and padded" {
    try expectStr("003.14", time.formatNumber, .{ 3.14159, 2, 3 });
    try expectStr("1200", time.formatNumber, .{ 1234.5678, -2, 0 });
    try expectStr("7", time.formatNumber, .{ 7.25, 0, 0 });
    try expectStr("-03", time.formatNumber, .{ -2.5, 0, 2 });
    try expectStr("1.5", time.formatNumber, .{ 1.5, null, 0 });
    try expectStr("09.500", time.formatNumber, .{ 9.5, 3, 2 });
}

test "time: MET strings" {
    try expectStr("01/01:02:03.250", time.dhmsToMetStr, .{ 1, 1, 2, 3.25, 1, 3, 2, '/' });
    try expectStr("-00/00:00:00.500", time.secToDhmsStr, .{ -0.5, 3 });
    // rounded seconds carry into the hour
    try expectStr("00/01:00:00.000", time.secToDhmsStr, .{ 3599.9996, 3 });
    try expectStr("12/03:04:05", time.secToDhmsStr, .{ 12 * 86400 + 11045.4, 0 });
}

test "time: ISO and day-of-year strings" {
    try expectStr("2007-04-05T12:00:07Z", time.ymdhmsToIso, .{ 2007, 4, 5, 12, 0, 7, true, "Z", 0 });
    try expectStr("1999-12-31 16:00:00.250-08:00", time.ymdhmsToIso, .{ 1999, 12, 31, 16, 0, 0.25, false, "-08:00", 3 });
    try expectStr("2000-01-01 12:00:00", time.j2ksToYmdhmsStr, .{ 0, 0 });
    try expectStr("2000-01-01 12:00:01.5", time.j2ksToYmdhmsStr, .{ 1.5, 1 });
    // rounded seconds carry through the minute, hour, day, month, and year
    try expectStr("2025-01-01 00:00:00.000", time.j2ksToYmdhmsStr, .{ time.ymdhmsToJ2ks(2024, 12, 31, 23, 59, 59.9996), 3 });
    try expectStr("1999-01-01 00:00:00", time.j2ksToYmdhmsStr, .{ time.ymdhmsToJ2ks(1998, 12, 31, 23, 59, 59.5), 0 });
    try expectStr("2025:001:00:00:00.000", time.j2ksToYDoyHmsStr, .{ time.ymdhmsToJ2ks(2024, 12, 31, 23, 59, 59.9996), 3 });
    try expectStr("2024:060:12:30:00", time.j2ksToYDoyHmsStr, .{ time.ymdhmsToJ2ks(2024, 2, 29, 12, 30, 0), 0 });
    try expectStr("2024:366:23:59:59.999", time.yDoyHmsToStr, .{ 2024, 366, 23, 59, 59.999, 3 });
}
