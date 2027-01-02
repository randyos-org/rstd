//! GPS time: seconds past the GPS epoch, continuous like TAI, and the same
//! time as weeks, days, hours, minutes, and seconds (`Wdhms`). The navigation
//! messages send the week modulo a limit (IS-GPS-200), so a week number rolls
//! over; `Wdhms` keeps the limit and the count of rollovers with the week.
//! Each function takes a scalar or a `@Vector` of times alike
//! (`rstd.math.lanes`) and returns that shape.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;
const units = rstd.units;
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const splat = lanes.splat;
const divmod = rstd.math.divmod;
const floor = rstd.math.floor;
const round = rstd.math.round;
const Lsk = time.Lsk;
const day2sec = units.day2sec;
const hr2sec = units.hr2sec;
const min2sec = units.min2sec;
const week2sec = units.week2day * day2sec;

// * MJD GPS: Jan 06 1980 00:00:00.000 UTC
pub const gpst_epoch_tai_j2ks = -630763181.0;

/// Weeks before the week number of the legacy navigation message wraps: it
/// has 10 bits (IS-GPS-200).
pub const legacy_weeks = 1024;
/// Weeks before the week number of the CNAV message wraps: it has 13 bits
/// (IS-GPS-200).
pub const cnav_weeks = 8192;
/// The legacy rollovers so far, in GPS seconds: 1999-08-22 and 2019-04-07 at
/// 00:00:00 GPS time. The next is on 2038-11-21.
pub const legacy_rollovers = [_]f64{ 1 * legacy_weeks * week2sec, 2 * legacy_weeks * week2sec };

/// How a week number counts: up from the epoch without end (`full`), modulo
/// the week limit of a navigation message, or not known.
pub const WeekLimit = enum {
    unknown,
    full,
    legacy,
    cnav,

    /// Weeks before the number wraps; null for `full` and `unknown`.
    pub fn weeks(limit: WeekLimit) ?i64 {
        return switch (limit) {
            .unknown, .full => null,
            .legacy => legacy_weeks,
            .cnav => cnav_weeks,
        };
    }
};

pub const WeekError = error{ UnknownWeekLimit, UnknownRollover };

/// A GPS time as the rollovers of its week number, the week, and the day,
/// hour, minute (`i64` lanes), and second (`F`) within it. `rollover` is 0
/// for a `full` week, and null where it is not known.
pub fn Wdhms(comptime F: type) type {
    const I = lanes.I64(F);
    return struct {
        rollover: ?I,
        week: I,
        day: I,
        hour: I,
        minute: I,
        second: F,
        limit: WeekLimit,
    };
}

pub fn taiJ2ksToGpst(tai: anytype) Real(@TypeOf(tai)) {
    const F = Real(@TypeOf(tai));
    return tai - splat(F, gpst_epoch_tai_j2ks);
}

pub fn gpstToTaiJ2ks(gpst: anytype) Real(@TypeOf(gpst)) {
    const F = Real(@TypeOf(gpst));
    return gpst + splat(F, gpst_epoch_tai_j2ks);
}

pub fn utcJ2ksToGpst(lsk: Lsk, utc: anytype, leap: ?Real(@TypeOf(utc))) Real(@TypeOf(utc)) {
    const tai = time.utcJ2ksToTaiJ2ks(lsk, utc, leap);
    return taiJ2ksToGpst(tai);
}

pub fn gpstToUtcJ2ks(lsk: Lsk, gpst: anytype, leap: ?Real(@TypeOf(gpst))) Real(@TypeOf(gpst)) {
    const tai = gpstToTaiJ2ks(gpst);
    return time.taiJ2ksToUtcJ2ks(lsk, tai, leap);
}

/// `gpst` as weeks counted by `limit`, the seconds rounded to `sec_digits`
/// decimals when given, before the split, so a rounded minute carries into
/// every field. A time before the epoch has a negative week and a day and
/// time past its start.
pub fn gpstToWdhms(gpst: anytype, limit: WeekLimit, sec_digits: ?u8) WeekError!Wdhms(Real(@TypeOf(gpst))) {
    const F = Real(@TypeOf(gpst));
    const I = lanes.I64(F);
    if (limit == .unknown) return error.UnknownWeekLimit;
    const scalar = splat(F, std.math.pow(f64, 10, @floatFromInt(sec_digits orelse 0)));
    var tmp = @as(F, gpst) * scalar;
    if (sec_digits != null) tmp = round(tmp);
    const w, tmp = divmod(tmp, splat(F, week2sec) * scalar);
    const d, tmp = divmod(tmp, splat(F, day2sec) * scalar);
    const h, tmp = divmod(tmp, splat(F, hr2sec) * scalar);
    const m, tmp = divmod(tmp, splat(F, min2sec) * scalar);
    const total: I = @intFromFloat(w);
    const n = splat(I, limit.weeks() orelse 0);
    const wraps = limit.weeks() != null;
    return .{
        .rollover = if (wraps) @divFloor(total, n) else splat(I, 0),
        .week = if (wraps) @mod(total, n) else total,
        .day = @intFromFloat(d),
        .hour = @intFromFloat(h),
        .minute = @intFromFloat(m),
        .second = tmp / scalar,
        .limit = limit,
    };
}

/// `t` with its rollover set so that it falls nearest the GPS time `near`,
/// such as a week number broadcast with no rollover count.
pub fn withRolloverNear(t: anytype, near: @FieldType(@TypeOf(t), "second")) WeekError!@TypeOf(t) {
    const F = @FieldType(@TypeOf(t), "second");
    const I = lanes.I64(F);
    const n = t.limit.weeks() orelse return switch (t.limit) {
        .unknown => error.UnknownWeekLimit,
        else => t,
    };
    const cycle = splat(F, @floatFromInt(n * week2sec));
    const offset = withinCycle(t);
    var resolved = t;
    resolved.rollover = @as(I, @intFromFloat(floor((near - offset) / cycle + splat(F, 0.5))));
    return resolved;
}

/// The GPS time of `t`.
pub fn wdhmsToGpst(t: anytype) WeekError!@FieldType(@TypeOf(t), "second") {
    const F = @FieldType(@TypeOf(t), "second");
    const I = lanes.I64(F);
    const n = switch (t.limit) {
        .unknown => return error.UnknownWeekLimit,
        .full => return withinCycle(t),
        .legacy, .cnav => t.limit.weeks().?,
    };
    const rollover = t.rollover orelse return error.UnknownRollover;
    const weeks: F = @floatFromInt(rollover * splat(I, n));
    return weeks * splat(F, week2sec) + withinCycle(t);
}

/// The seconds of the week, day, and time of `t`, without its rollovers.
fn withinCycle(t: anytype) @FieldType(@TypeOf(t), "second") {
    const F = @FieldType(@TypeOf(t), "second");
    const w: F = @floatFromInt(t.week);
    const d: F = @floatFromInt(t.day);
    const h: F = @floatFromInt(t.hour);
    const m: F = @floatFromInt(t.minute);
    return w * splat(F, week2sec) + d * splat(F, day2sec) + h * splat(F, hr2sec) + m * splat(F, min2sec) + t.second;
}

pub fn taiJ2ksToWdhms(tai: anytype, limit: WeekLimit, sec_digits: ?u8) WeekError!Wdhms(Real(@TypeOf(tai))) {
    return gpstToWdhms(taiJ2ksToGpst(tai), limit, sec_digits);
}

pub fn wdhmsToTaiJ2ks(t: anytype) WeekError!@FieldType(@TypeOf(t), "second") {
    return gpstToTaiJ2ks(try wdhmsToGpst(t));
}

/// `leap` is TAI - UTC, or null to look it up.
pub fn utcJ2ksToWdhms(lsk: Lsk, utc: anytype, leap: ?Real(@TypeOf(utc)), limit: WeekLimit, sec_digits: ?u8) WeekError!Wdhms(Real(@TypeOf(utc))) {
    return gpstToWdhms(utcJ2ksToGpst(lsk, utc, leap), limit, sec_digits);
}

/// `leap` is TAI - UTC, or null to look it up.
pub fn wdhmsToUtcJ2ks(lsk: Lsk, t: anytype, leap: ?@FieldType(@TypeOf(t), "second")) WeekError!@FieldType(@TypeOf(t), "second") {
    return gpstToUtcJ2ks(lsk, try wdhmsToGpst(t), leap);
}

/// The older names.
pub const gpstToTai = gpstToTaiJ2ks;
pub const gpstToUtc = gpstToUtcJ2ks;
pub const taiToGpst = taiJ2ksToGpst;
pub const utcToGpst = utcJ2ksToGpst;

test {
    _ = @import("_test/gpst.zig");
}
