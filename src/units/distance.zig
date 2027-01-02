//! Distance units, in meters, their SPICE names, and conversions between
//! them.

const rstd = @import("rstd");
const constants = rstd.units.constants;
const jy2day = constants.jy2day;
const day2sec = constants.day2sec;
const _ft2m = constants._ft2m;
const _au2m = constants._au2m;
const _pc2au = constants._pc2au;
const _lightspeed = constants._lightspeed;

/// Distance unit names of SPICE (`CONVRT`).
pub const SpiceDistUnits = enum {
    m,
    km,
    cm,
    mm,
    ft,
    inch,
    yd,
    mi,
    nmi,
    au,
    pc,
    ls,
    ly,

    pub fn spiceName(u: SpiceDistUnits) []const u8 {
        return switch (u) {
            .m => "METERS",
            .km => "KILOMETERS",
            .cm => "CENTIMETERS",
            .mm => "MILLIMETERS",
            .ft => "FEET",
            .inch => "INCHES",
            .yd => "YARDS",
            .mi => "STATUTE_MILES",
            .nmi => "NAUTICAL_MILES",
            .au => "AU",
            .pc => "PARSECS",
            .ls => "LIGHTSECS",
            .ly => "LIGHTYEARS",
        };
    }

    pub fn toDistUnits(u: SpiceDistUnits) DistUnits {
        return @field(DistUnits, @tagName(u));
    }
};

pub const DistUnits = enum {
    m, // meters
    km, // kilometers
    cm, // centimeters
    mm, // millimeters
    ft, // feet
    inch, // inches
    yd, // yards
    mi, // statute miles
    nmi, // nautical miles
    au, // astronomical units
    pc, // parsecs (seconds of parallax)
    ls, // light-seconds
    ly, // light-years (Julian per IAU76 convention)

    /// Meters per unit, so you multiply by this to get meters.
    pub fn value(u: DistUnits) f64 {
        return switch (u) {
            .m => 1.0,
            .km => 1000.0,
            .cm => 0.01,
            .mm => 0.001,
            .ft => _ft2m,
            .inch => _ft2m / 12.0,
            .yd => 3 * _ft2m,
            .mi => 5280 * _ft2m,
            .nmi => 1852,
            .au => _au2m,
            .pc => _pc2au * _au2m,
            .ls => _lightspeed,
            .ly => _lightspeed * jy2day * day2sec,
        };
    }
};

pub const du_default = DistUnits.km;

pub fn toOutDistUnits(x: f64, outdist: DistUnits, inunit: DistUnits) f64 {
    if (inunit == outdist) return x;
    return x * (inunit.value() / outdist.value());
}

pub fn toOutPerDistUnits(x: f64, outdist: DistUnits, inunit: DistUnits) f64 {
    if (inunit == outdist) return x;
    return x * (outdist.value() / inunit.value());
}
