//! Tests of `../now.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

const L = time.Lsk.naif0012;

test "time: the clock" {
    // after 2026 and before 2200
    const now = time.nowUtcJ2ks(std.testing.io);
    try std.testing.expect(now > time.ymdhmsToJ2ks(2026, 1, 1, 0, 0, 0) and now < time.ymdhmsToJ2ks(2200, 1, 1, 0, 0, 0));
    try std.testing.expect(time.nowTaiJ2ks(L, std.testing.io) - now >= 37);
}
