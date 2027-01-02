//! Mass units, in kilograms, and conversions between them.

const rstd = @import("rstd");
const constants = rstd.units.constants;
const _slug2kg = constants._slug2kg;
const _lbm2kg = constants._lbm2kg;

pub const MassUnits = enum {
    g, // grams
    kg, // kilograms
    slug, // slugs
    lbm, // pound-mass

    /// Kilograms per unit, so you multiply by this to get kilograms.
    pub fn value(u: MassUnits) f64 {
        return switch (u) {
            .g => 1.0 / 1000.0,
            .kg => 1.0,
            .slug => _slug2kg,
            .lbm => _lbm2kg,
        };
    }
};

pub const mu_default = MassUnits.kg;

pub fn toOutMassUnits(x: f64, outmass: MassUnits, inunit: MassUnits) f64 {
    if (inunit == outmass) return x;
    return x * (inunit.value() / outmass.value());
}

pub fn toOutPerMassUnits(x: f64, outmass: MassUnits, inunit: MassUnits) f64 {
    if (inunit == outmass) return x;
    return x * (outmass.value() / inunit.value());
}
