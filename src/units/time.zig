//! Time units, in seconds, and conversions between them.

const rstd = @import("rstd");
const constants = rstd.units.constants;
const jy2day = constants.jy2day;
const day2sec = constants.day2sec;
const min2sec = constants.min2sec;
const hr2sec = constants.hr2sec;
const cy2y = constants.cy2y;

pub const TimeUnits = enum {
    s, // seconds
    m, // minutes
    h, // hours
    d, // days
    jy, // julian years
    cy, // julian centuries
    tenkd, // 10,000 days
    ky, // kiloyear aka julian millennium

    /// Seconds per unit, so you multiply by this to get seconds.
    pub fn value(u: TimeUnits) f64 {
        return switch (u) {
            .s => 1.0,
            .m => min2sec,
            .h => hr2sec,
            .d => day2sec,
            .jy => jy2day * day2sec,
            .cy => cy2y * jy2day * day2sec,
            .tenkd => 1e4 * day2sec,
            .ky => 1000 * jy2day * day2sec,
        };
    }
};

pub const tu_default = TimeUnits.s;

pub fn toOutTimeUnits(x: f64, outtime: TimeUnits, inunit: TimeUnits) f64 {
    if (inunit == outtime) return x;
    return x * (inunit.value() / outtime.value());
}

pub fn toOutPerTimeUnits(x: f64, outtime: TimeUnits, inunit: TimeUnits) f64 {
    if (inunit == outtime) return x;
    return x * (outtime.value() / inunit.value());
}
