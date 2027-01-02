//! Tests of `../local_time.zig`.

const std = @import("std");
const sysinfo = @import("builtin");
const rstd = @import("rstd");
const local_time = rstd.windows.local_time;

test "local time: the first and the last times that Windows is asked for" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    // 1601 to 1970: 369 years, 89 of them leap years
    try std.testing.expectEqual((369 * 365 + 89) * 86400.0, local_time.seconds_to_1970);
    for ([_]f64{ local_time.first_ticks, local_time.last_ticks }) |ticks| for ([_]f64{ -7200, 7200 }) |beside| {
        const offset = local_time.offsetAt(ticks / local_time.ticks_per_second - local_time.seconds_to_1970 + beside);
        try std.testing.expect(@abs(offset) <= 14 * std.time.s_per_hour);
    };
}
