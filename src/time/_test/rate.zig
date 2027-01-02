//! Tests of `../rate.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

const L = time.Lsk.naif0012;

test "time: a TAI time on each clock" {
    const utc = time.ymdhmsToJ2ks(2020, 7, 1, 12, 0, 0);
    const tai = utc + 37;
    try std.testing.expectEqual(tai, try time.taiJ2ksToRate(L, tai, .tai));
    try std.testing.expectEqual(utc, try time.taiJ2ksToRate(L, tai, .utc));
    try std.testing.expectEqual(tai + 32.184, try time.taiJ2ksToRate(L, tai, .tt));
    try std.testing.expectEqual(time.ttJ2ksToEtJ2ks(L, tai + 32.184), try time.taiJ2ksToRate(L, tai, .t_eph));
    try std.testing.expectEqual(1593604800.0, try time.taiJ2ksToRate(L, tai, .unix));
    try std.testing.expectEqual(utc - 4 * 3600, try time.taiJ2ksToRate(L, tai, .us_et));
    try std.testing.expectEqual(utc - 7 * 3600, try time.taiJ2ksToRate(L, tai, .us_pt));
}

test "time: a vector of TAI times on each clock" {
    const V = @Vector(3, f64);
    const tai: V = .{ -1e9, time.ymdhmsToJ2ks(2020, 7, 1, 12, 0, 37), 8e8 };
    inline for (@typeInfo(time.BaseClockRate).@"enum".field_names) |name| {
        const r = @field(time.BaseClockRate, name);
        const got = try time.taiJ2ksToRate(L, tai, r);
        inline for (0..3) |i| try std.testing.expectEqual(try time.taiJ2ksToRate(L, tai[i], r), got[i]);
    }
}
