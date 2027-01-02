//! Angle units, in arcseconds, and conversions between them.

const rstd = @import("rstd");
const _rad2as = rstd.units.constants._rad2as;

pub const AngleUnits = enum {
    asec, // arcseconds
    amin, // arcminutes
    deg, // degrees
    rev, // revolutions
    rad, // radians

    /// Arcseconds per unit, so you multiply by this to get arcseconds.
    pub fn value(u: AngleUnits) f64 {
        return switch (u) {
            .asec => 1.0,
            .amin => 60.0,
            .deg => 3600.0,
            .rev => 360 * 3600.0,
            .rad => _rad2as,
        };
    }
};

pub const au_default = AngleUnits.deg;

pub fn toOutAngleUnits(x: f64, outangle: AngleUnits, inunit: AngleUnits) f64 {
    if (inunit == outangle) return x;
    return x * (inunit.value() / outangle.value());
}

pub fn toOutPerAngleUnits(x: f64, outangle: AngleUnits, inunit: AngleUnits) f64 {
    if (inunit == outangle) return x;
    return x * (outangle.value() / inunit.value());
}
