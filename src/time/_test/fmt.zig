//! Tests of `../fmt.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const TimeFormat = time.TimeFormat;

test "time: time formats parse by name or first letter" {
    try std.testing.expectEqual(TimeFormat.dhms, try TimeFormat.parse("DHMS"));
    try std.testing.expectEqual(TimeFormat.dhms, try TimeFormat.parse("t"));
    try std.testing.expectEqual(TimeFormat.d, try TimeFormat.parse("days"));
    try std.testing.expectEqual(TimeFormat.ymdhms, try TimeFormat.parse("Ymdhms"));
    try std.testing.expectEqual(TimeFormat.y_doy_hms, try TimeFormat.parse("GMT"));
    try std.testing.expectError(error.UnknownTimeFormat, TimeFormat.parse("x"));
    try std.testing.expectError(error.UnknownTimeFormat, TimeFormat.parse(""));
}

test "time: seconds in each format" {
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try time.fmt.j2ksAsFmtStr(&w, 5400, .h, 2, 0);
    try std.testing.expectEqualStrings("1.50", w.buffered());
    w = .fixed(&buf);
    try time.fmt.j2ksAsFmtStr(&w, 5400, .dhms, 3, 0);
    try std.testing.expectEqualStrings("00/01:30:00.000", w.buffered());
    w = .fixed(&buf);
    const f: time.TimeFormatter = .{ .time_format = .m, .digits = 1, .zeropad = 2 };
    try f.j2ksAsFmtStr(&w, 90);
    try std.testing.expectEqualStrings("01.5", w.buffered());
    try std.testing.expectEqual(1.5, f.j2ksAsFmt(90).float);
    try std.testing.expectEqual(@as(i64, 2000), time.fmt.j2ksAsFmt(0, .ymdhms, null).ymdhms[0]);
}
