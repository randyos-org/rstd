//! Tests of `../leaps.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

const L = time.Lsk.naif0012;

test "time: a leap second and the next second share one TAI" {
    const before = time.ymdhmsToJ2ks(2016, 12, 31, 23, 59, 59);
    const after = time.ymdhmsToJ2ks(2017, 1, 1, 0, 0, 0);
    try std.testing.expectEqual(36.0, time.getLeapsAtUtcJ2ks(L, before));
    try std.testing.expectEqual(37.0, time.getLeapsAtUtcJ2ks(L, after));
    try std.testing.expectEqual(time.utcJ2ksToTaiJ2ks(L, before, null) + 2, time.utcJ2ksToTaiJ2ks(L, after, null));
    try std.testing.expectEqual(after, time.taiJ2ksToUtcJ2ks(L, time.utcJ2ksToTaiJ2ks(L, after, null), null));
    try std.testing.expectEqual(before, time.taiJ2ksToUtcJ2ks(L, time.utcJ2ksToTaiJ2ks(L, before, null), null));
}
