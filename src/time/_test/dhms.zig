//! Tests of `../dhms.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const expect = @import("expect.zig");

test "time: days, hours, minutes, and seconds" {
    const d, const h, const m, const s, const sign = time.secToDhms(86400 + 3723.25, null);
    try std.testing.expectEqual(.{ @as(i64, 1), @as(i64, 1), @as(i64, 2), 3.25, @as(i64, 1) }, .{ d, h, m, s, sign });
    try std.testing.expectEqual(86400 + 3723.25, time.dhmsToSec(1, 1, 2, 3.25, 1));
    // negative spans split their magnitude and keep the sign apart
    try std.testing.expectEqual(.{ @as(i64, 0), @as(i64, 0), @as(i64, 0), 0.5, @as(i64, -1) }, time.secToDhms(-0.5, null));
    try std.testing.expectEqual(-60.5, time.dhmsToSec(0, 0, 1, 0.5, -1));
    // seconds rounded up to a whole hour carry into the hour, not to minute 60
    try std.testing.expectEqual(.{ @as(i64, 0), @as(i64, 1), @as(i64, 0), 0.0, @as(i64, 1) }, time.secToDhms(3599.9996, 3));
    // rounded seconds carry into every field
    for (0..17) |i| {
        const x = 86400.0 * (@as(f64, @floatFromInt(i)) - 8) / 13.0;
        const dd, const hh, const mm, const ss, const sg = time.secToDhms(x, 3);
        try std.testing.expect(hh < 24 and mm < 60 and ss < 60);
        try std.testing.expectApproxEqAbs(x, time.dhmsToSec(@as(f64, @floatFromInt(dd)), @floatFromInt(hh), @floatFromInt(mm), ss, @floatFromInt(sg)), 0.0005);
    }
}

test "time: spans of a vector of times" {
    const V = @Vector(4, f64);
    const x: V = .{ -0.5, 3599.9996, -86400 * 3 - 61.25, 12 * 86400 + 11045.4 };
    const f = struct {
        fn dhms(t: f64) time.Dhms(f64) {
            return time.secToDhms(t, 3);
        }
    };
    const got = time.secToDhms(x, 3);
    try expect.expectLanes(x, got, f.dhms);
    const back = time.dhmsToSec(@as(V, @floatFromInt(got[0])), @floatFromInt(got[1]), @floatFromInt(got[2]), got[3], @floatFromInt(got[4]));
    inline for (0..4) |i| try std.testing.expectApproxEqAbs(x[i], back[i], 0.0005);
}
