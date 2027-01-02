//! Times for the tests of `../`.

const rstd = @import("rstd");
const time = rstd.time;

/// Seconds since the start of 1970 of a date and time in Universal Time.
pub fn seconds(y: f64, mo: f64, d: f64, h: f64, m: f64, s: f64) f64 {
    return time.utcJ2ksToUnix(time.ymdhmsToJ2ks(y, mo, d, h, m, s));
}
