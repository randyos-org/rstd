//! Tests of `../rule_time.zig`.

const std = @import("std");
const rstd = @import("rstd");
const rule_time = rstd.time.tz.rule_time;
const unix = @import("unix.zig");

test "time zones: days and times as the source files write them" {
    try std.testing.expectEqual(@as(i64, 2 * 3600 + 30 * 60), try rule_time.readTime("2:30"));
    try std.testing.expectEqual(@as(i64, -(3600 + 2)), try rule_time.readTime("-1:00:02"));
    try std.testing.expectEqual(@as(i64, 0), try rule_time.readTime("-"));
    try std.testing.expectError(error.Malformed, rule_time.readTime("1:2:3:4"));
    // the second Sunday of March 2026, and the last Sunday of October
    const march: rule_time.When = try .parse(&.{ "Mar", "Sun>=8", "2:00s" });
    try std.testing.expectEqual(rule_time.Clock.standard, march.clock);
    try std.testing.expectEqual(@as(i64, @intFromFloat(unix.seconds(2026, 3, 8, 2, 0, 0))), march.inYear(2026));
    const october: rule_time.When = try .parse(&.{ "Oct", "lastSun", "1:00u" });
    try std.testing.expectEqual(@as(i64, @intFromFloat(unix.seconds(2026, 10, 25, 1, 0, 0))), october.inYear(2026));
    try std.testing.expectError(error.Malformed, rule_time.When.parse(&.{"Ju"}));
    try std.testing.expect(rule_time.isAbbreviation("Li", "Link") and !rule_time.isAbbreviation("", "Link"));
}
