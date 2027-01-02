//! Checks shared by the time tests.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

pub fn expectYmdhms(expected: [6]f64, j2ks: f64, tolerance: f64) !void {
    const got = time.j2ksToYmdhms(j2ks, null);
    inline for (0..5) |i| try std.testing.expectEqual(@as(i64, @intFromFloat(expected[i])), got[i]);
    try std.testing.expectApproxEqAbs(expected[5], got[5], tolerance);
}

pub fn jdToJ2ks(jd: f64) f64 {
    return (jd - time.jd_j2k) * time.day2sec;
}

/// Each lane of the tuple `got` equals the tuple `f(x[i])` of scalars.
pub fn expectLanes(x: anytype, got: anytype, comptime f: anytype) !void {
    const n = @typeInfo(@TypeOf(x)).vector.len;
    inline for (0..n) |i| {
        const want = f(x[i]);
        inline for (0..want.len) |j| try std.testing.expectEqual(want[j], got[j][i]);
    }
}
