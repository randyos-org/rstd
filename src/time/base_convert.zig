//! Conversions between time scales as j2ks: UTC (without leap seconds),
//! TAI, TT, ET (TDB by the SPICE `DELTET` model), UT1, and Unix time; GPS time
//! is in `gpst.zig`. Each function takes a scalar or a `@Vector` of times alike
//! (`rstd.math.lanes`) and returns that shape.

const rstd = @import("rstd");
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const splat = lanes.splat;
const leaps = rstd.time.leaps;
const naif0012_tls = @import("naif0012.zig");
const gpst = rstd.time.gpst;

// * Unix: Jan 1 1970 00:00:00.000 UTC
pub const unix_utc_j2ks = -946728000.0;

/// The leapseconds kernel values the conversions use (`DELTET/...`). ET - TT
/// follows the heliocentric orbit of the Earth-Moon barycenter (EMB), after
/// Moyer, T.D., Transformation from Proper Time on Earth to Coordinate Time in
/// Solar System Barycentric Space-Time Frame of Reference, Part 2, Celestial
/// Mechanics 23 (1981), pages 58-59. The paper differs from the kernel values
/// in the last digit; the kernel values are used, as JPL products do.
pub const Lsk = struct {
    /// TT - TAI.
    delta_t_a: f64,
    /// 2 sqrt(mu_sun a_emb) / c^2, the coefficient of sin E (Moyer eq. 2).
    k: f64,
    /// Eccentricity of the EMB orbit.
    eb: f64,
    /// Mean anomaly of the EMB at J2000 TT, and its mean motion.
    m: [2]f64,
    /// TAI - UTC and the UTC epoch it starts at, in pairs.
    delta_at: []const f64,

    pub const naif0012: Lsk = .{
        .delta_t_a = naif0012_tls.delta_t_a,
        .k = naif0012_tls.k,
        .eb = naif0012_tls.eb,
        .m = naif0012_tls.m,
        .delta_at = &naif0012_tls.delta_at,
    };
};

/// ET - TT at `tt`.
pub fn embKepler(lsk: Lsk, tt: anytype) Real(@TypeOf(tt)) {
    const F = Real(@TypeOf(tt));
    const m = splat(F, lsk.m[0]) + splat(F, lsk.m[1]) * @as(F, tt);
    return splat(F, lsk.k) * @sin(m + splat(F, lsk.eb) * @sin(m));
}

pub fn etJ2ksToTtJ2ks(lsk: Lsk, et: anytype) Real(@TypeOf(et)) {
    const F = Real(@TypeOf(et));
    // Since K*M1*(1+EB) is quite small (on the order of 10**-9)
    // 3 iterations should get us as close as we can get to the
    // solution for TDT
    var tt: F = et;
    for (0..3) |_| {
        tt = et - embKepler(lsk, tt);
    }
    return tt;
}

pub fn utcJ2ksToEtJ2ks(lsk: Lsk, utc: anytype) Real(@TypeOf(utc)) {
    const tai = utcJ2ksToTaiJ2ks(lsk, utc, null);
    const tt = taiJ2ksToTtJ2ks(lsk, tai);
    return ttJ2ksToEtJ2ks(lsk, tt);
}

pub fn etJ2ksToUtcJ2ks(lsk: Lsk, et: anytype) Real(@TypeOf(et)) {
    const tt = etJ2ksToTtJ2ks(lsk, et);
    const tai = ttJ2ksToTaiJ2ks(lsk, tt);
    return taiJ2ksToUtcJ2ks(lsk, tai, null);
}

pub fn etJ2ksToUt1J2ks(lsk: Lsk, et: anytype, dut1: Real(@TypeOf(et))) Real(@TypeOf(et)) {
    const utc = etJ2ksToUtcJ2ks(lsk, et);
    return utcJ2ksToUt1J2ks(utc, dut1);
}

pub fn ttJ2ksToEtJ2ks(lsk: Lsk, tt: anytype) Real(@TypeOf(tt)) {
    return tt + embKepler(lsk, tt);
}

pub fn taiJ2ksToTtJ2ks(lsk: Lsk, tai: anytype) Real(@TypeOf(tai)) {
    const F = Real(@TypeOf(tai));
    return tai + splat(F, lsk.delta_t_a);
}

pub fn ttJ2ksToTaiJ2ks(lsk: Lsk, tt: anytype) Real(@TypeOf(tt)) {
    const F = Real(@TypeOf(tt));
    return tt - splat(F, lsk.delta_t_a);
}

/// `leap` is TAI - UTC, or null to look it up.
pub fn taiJ2ksToUtcJ2ks(lsk: Lsk, tai: anytype, leap: ?Real(@TypeOf(tai))) Real(@TypeOf(tai)) {
    const l = leap orelse leaps.getLeapsAtTaiJ2ks(lsk, tai);

    // tai = utc + leap
    return tai - l;
}

pub fn utcJ2ksToUt1J2ks(utc: anytype, dut1: Real(@TypeOf(utc))) Real(@TypeOf(utc)) {
    return utc + dut1;
}

pub fn ut1J2ksToUtcJ2ks(ut1: anytype, dut1: Real(@TypeOf(ut1))) Real(@TypeOf(ut1)) {
    return ut1 - dut1;
}

/// `leap` is TAI - UTC, or null to look it up.
pub fn utcJ2ksToTaiJ2ks(lsk: Lsk, utc: anytype, leap: ?Real(@TypeOf(utc))) Real(@TypeOf(utc)) {
    const l = leap orelse leaps.getLeapsAtUtcJ2ks(lsk, utc);

    // tai = utc + leap
    return utc + l;
}

pub fn unixToUtcJ2ks(unix: anytype) Real(@TypeOf(unix)) {
    const F = Real(@TypeOf(unix));
    return unix + splat(F, unix_utc_j2ks);
}

pub fn utcJ2ksToUnix(utc: anytype) Real(@TypeOf(utc)) {
    const F = Real(@TypeOf(utc));
    return utc - splat(F, unix_utc_j2ks);
}

/// The GPS time conversions, now in `gpst.zig`.
pub const gpst_epoch_tai_j2ks = gpst.gpst_epoch_tai_j2ks;
pub const taiJ2ksToGpst = gpst.taiJ2ksToGpst;
pub const gpstToTaiJ2ks = gpst.gpstToTaiJ2ks;
pub const utcJ2ksToGpst = gpst.utcJ2ksToGpst;
pub const gpstToUtcJ2ks = gpst.gpstToUtcJ2ks;
pub const taiToGpst = gpst.taiJ2ksToGpst;
pub const gpstToTai = gpst.gpstToTaiJ2ks;
pub const utcToGpst = gpst.utcJ2ksToGpst;
pub const gpstToUtc = gpst.gpstToUtcJ2ks;

/// The older names.
pub const etToTt = etJ2ksToTtJ2ks;
pub const etToUt1 = etJ2ksToUt1J2ks;
pub const etToUtc = etJ2ksToUtcJ2ks;
pub const taiToTt = taiJ2ksToTtJ2ks;
pub const taiToUtc = taiJ2ksToUtcJ2ks;
pub const ttToEt = ttJ2ksToEtJ2ks;
pub const ttToTai = ttJ2ksToTaiJ2ks;
pub const unixToUtc = unixToUtcJ2ks;
pub const ut1ToUtc = ut1J2ksToUtcJ2ks;
pub const utcToEt = utcJ2ksToEtJ2ks;
pub const utcToTai = utcJ2ksToTaiJ2ks;
pub const utcToUnix = utcJ2ksToUnix;
pub const utcToUt1 = utcJ2ksToUt1J2ks;

test {
    _ = @import("_test/base_convert.zig");
}
