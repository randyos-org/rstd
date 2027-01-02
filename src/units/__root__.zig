//! Units of time, distance, mass, and angle, and values that carry them: a
//! `Uval` (`uval.zig`) holds a value with a unit and an integer power for
//! each of the four dimensions, and converts as it combines with others.
//! Each unit enum gives the SI amount in one unit (`value`): seconds, meters,
//! kilograms, or arcseconds.

const uval = @import("uval.zig");
const ufuncs = @import("ufuncs.zig");
pub const constants = @import("constants.zig");
pub const time = @import("time.zig");
pub const distance = @import("distance.zig");
pub const mass = @import("mass.zig");
pub const angle = @import("angle.zig");
pub const quantities = @import("quantities.zig");

/// Dimensions that do not match, or an operation the units do not allow.
pub const UnitError = error{UnitError};

pub const jy2day = constants.jy2day;
pub const day2sec = constants.day2sec;
pub const hr2sec = constants.hr2sec;
pub const min2sec = constants.min2sec;
pub const sec2day = constants.sec2day;
pub const sec2hr = constants.sec2hr;
pub const sec2min = constants.sec2min;
pub const hr2min = constants.hr2min;
pub const day2min = constants.day2min;
pub const day2hr = constants.day2hr;
pub const week2day = constants.week2day;
pub const cy2y = constants.cy2y;
pub const _lightspeed = constants._lightspeed;
pub const _cavendish_g = constants._cavendish_g;
pub const clight = constants.clight;
pub const G = constants.G;
pub const g0 = constants.g0;

pub const TimeUnits = time.TimeUnits;
pub const tu_default = time.tu_default;
pub const toOutTimeUnits = time.toOutTimeUnits;
pub const toOutPerTimeUnits = time.toOutPerTimeUnits;

pub const SpiceDistUnits = distance.SpiceDistUnits;
pub const DistUnits = distance.DistUnits;
pub const du_default = distance.du_default;
pub const toOutDistUnits = distance.toOutDistUnits;
pub const toOutPerDistUnits = distance.toOutPerDistUnits;

pub const MassUnits = mass.MassUnits;
pub const mu_default = mass.mu_default;
pub const toOutMassUnits = mass.toOutMassUnits;
pub const toOutPerMassUnits = mass.toOutPerMassUnits;

pub const AngleUnits = angle.AngleUnits;
pub const au_default = angle.au_default;
pub const toOutAngleUnits = angle.toOutAngleUnits;
pub const toOutPerAngleUnits = angle.toOutPerAngleUnits;

pub const UnitizedValue = uval.UnitizedValue;
/// just a convenience alias
pub const Uval = UnitizedValue;
pub const Units = uval.Units;
pub const UnifyOptions = uval.UnifyOptions;

pub const vel = quantities.vel;
pub const accel = quantities.accel;
pub const force = quantities.force;
pub const newton = quantities.newton;

pub const uacos = ufuncs.uacos;
pub const uasin = ufuncs.uasin;
pub const uatan = ufuncs.uatan;
pub const ucos = ufuncs.ucos;
pub const usin = ufuncs.usin;
pub const utan = ufuncs.utan;
pub const uatan2 = ufuncs.uatan2;
pub const ufsum = ufuncs.ufsum;
pub const umax = ufuncs.umax;
pub const umin = ufuncs.umin;
pub const newTime = ufuncs.newTime;
pub const newDist = ufuncs.newDist;
pub const newMass = ufuncs.newMass;
pub const newAngle = ufuncs.newAngle;
pub const newAngleDot = ufuncs.newAngleDot;
pub const newAngleDdot = ufuncs.newAngleDdot;
pub const newVmag = ufuncs.newVmag;

test {
    _ = @import("_test/units.zig");
}
