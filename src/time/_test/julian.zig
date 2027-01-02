//! Tests of `../julian.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

test "time: modified Julian dates" {
    try std.testing.expectEqual(51544.5, time.toUsnoMjd(0));
    try std.testing.expectEqual(21545.0, time.toGsfcMjd(0));
}

test "time: modified Julian dates of a vector of times" {
    const V = @Vector(2, f64);
    try std.testing.expectEqual(V{ 51544.5, 51545.5 }, time.toUsnoMjd(V{ 0, 86400 }));
    try std.testing.expectEqual(V{ 21545.0, 21544.5 }, time.toGsfcMjd(V{ 0, -43200 }));
}
