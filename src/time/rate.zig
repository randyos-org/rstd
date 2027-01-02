//! The clocks a TAI time can be shown on, and the conversion to each.

const rstd = @import("rstd");
const time = rstd.time;
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const timezone = time.timezone;

pub const BaseClockRate = enum {
    /// Ticks with UTC (folds with UTC leaps); starts before UTC begins.
    unix,
    /// Ticks with TAI, but stretches and folds with leaps.
    utc,
    /// No leap seconds; ticks with TT, at a fixed offset for historical reasons.
    tai,
    /// No leap seconds.
    tt,
    /// SPICE relativistic time: ET = JPL T_eph = SPICE TDB.
    t_eph,
    /// Ticks with UTC and folds with UTC leaps and with DST; EST and EDT as
    /// one clock.
    us_et,
    /// CST and CDT as one clock, as `us_et`.
    us_ct,
    /// MST and MDT as one clock, as `us_et`.
    us_mt,
    /// PST and PDT as one clock, as `us_et`.
    us_pt,
};

pub const RateError = timezone.UsZonesError;

/// `tai` on the clock `r`, for a scalar or a `@Vector` of times.
pub fn taiJ2ksToRate(lsk: time.Lsk, tai: anytype, r: BaseClockRate) RateError!Real(@TypeOf(tai)) {
    const F = Real(@TypeOf(tai));
    const t: F = tai;
    return switch (r) {
        .tai => t,
        .tt => time.taiJ2ksToTtJ2ks(lsk, t),
        .t_eph => time.ttJ2ksToEtJ2ks(lsk, time.taiJ2ksToTtJ2ks(lsk, t)),
        .utc => time.taiJ2ksToUtcJ2ks(lsk, t, null),
        .unix => time.utcJ2ksToUnix(time.taiJ2ksToUtcJ2ks(lsk, t, null)),
        .us_et => try timezone.utcJ2ksToEasternJ2ks(time.taiJ2ksToUtcJ2ks(lsk, t, null)),
        .us_ct => try timezone.utcJ2ksToCentralJ2ks(time.taiJ2ksToUtcJ2ks(lsk, t, null)),
        .us_mt => try timezone.utcJ2ksToMountainJ2ks(time.taiJ2ksToUtcJ2ks(lsk, t, null)),
        .us_pt => try timezone.utcJ2ksToPacificJ2ks(time.taiJ2ksToUtcJ2ks(lsk, t, null)),
    };
}

/// The older names.
pub const taiToRate = taiJ2ksToRate;

test {
    _ = @import("_test/rate.zig");
}
