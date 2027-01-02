//! The current time, from the real-time clock of an `std.Io`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const Lsk = time.Lsk;

/// Seconds since the Unix epoch, from the real-time clock of `io`.
pub fn nowUnixSec(io: std.Io) f64 {
    const ns = std.Io.Clock.real.now(io).toNanoseconds();
    return @as(f64, @floatFromInt(ns)) / 1e9;
}

pub fn nowUtcJ2ks(io: std.Io) f64 {
    return time.unixToUtcJ2ks(nowUnixSec(io));
}

pub fn nowTaiJ2ks(lsk: Lsk, io: std.Io) f64 {
    return time.utcJ2ksToTaiJ2ks(lsk, nowUtcJ2ks(io), null);
}

/// The older names, with `sec` for J2000 seconds.
pub const nowUtcSec = nowUtcJ2ks;
pub const nowTaiSec = nowTaiJ2ks;

test {
    _ = @import("_test/now.zig");
}
