//! Units of common quantities.

const rstd = @import("rstd");
const Units = rstd.units.Units;

// common quantities and units
pub const vel: Units = .{ .dd = 1, .td = -1 };
pub const accel: Units = .{ .dd = 1, .td = -2 };
pub const force: Units = .{ .md = 1, .dd = 1, .td = -2 };
pub const newton: Units = .{ .md = 1, .dd = 1, .td = -2, .mu = .kg, .du = .m, .tu = .s };
