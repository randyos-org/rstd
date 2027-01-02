//! Functions of `UnitizedValue`s: the trig functions with angle units, sums
//! and extremes in common units, and constructors that check dimensions.

const std = @import("std");
const rstd = @import("rstd");
const units = rstd.units;
const uval = @import("uval.zig");
const Fsum = @import("../math/fsum.zig").Fsum;

const UnitError = units.UnitError;
const UnitizedValue = uval.UnitizedValue;
const TimeUnits = units.TimeUnits;
const DistUnits = units.DistUnits;
const MassUnits = units.MassUnits;
const AngleUnits = units.AngleUnits;
const _rad = AngleUnits.rad;

fn isUval(comptime T: type) bool {
    return T == UnitizedValue;
}

fn toF64(x: anytype) f64 {
    return switch (@typeInfo(@TypeOf(x))) {
        .comptime_int, .comptime_float => @as(f64, x),
        .int => @floatFromInt(x),
        .float => @floatCast(x),
        else => @compileError("not a number or a UnitizedValue: " ++ @typeName(@TypeOf(x))),
    };
}

fn dimensionless(x: UnitizedValue) bool {
    return x.td == 0 and x.dd == 0 and x.md == 0 and x.ad == 0;
}

// the unitized trig functions are prefixed with u.

/// `acos` of a dimensionless `x`, in angle unit `au`.
pub fn uacos(x: UnitizedValue, au: AngleUnits) UnitError!UnitizedValue {
    // the actual value of x should be dimensionless, but if the argument had
    // operations on UnitizedValue objects, we would need to handle it here.
    if (!dimensionless(x)) return error.UnitError;
    return UnitizedValue.init(std.math.acos(x.value), .{ .au = _rad, .ad = 1 }).toUnit(null, null, null, au);
}

/// `asin` of a dimensionless `x`, in angle unit `au`.
pub fn uasin(x: UnitizedValue, au: AngleUnits) UnitError!UnitizedValue {
    // the actual value of x should be dimensionless, but if the argument had
    // operations on UnitizedValue objects, we would need to handle it here.
    if (!dimensionless(x)) return error.UnitError;
    return UnitizedValue.init(std.math.asin(x.value), .{ .au = _rad, .ad = 1 }).toUnit(null, null, null, au);
}

/// `atan` of a dimensionless `x`, in angle unit `au`.
pub fn uatan(x: UnitizedValue, au: AngleUnits) UnitError!UnitizedValue {
    // the actual value of x should be dimensionless, but if the argument had
    // operations on UnitizedValue objects, we would need to handle it here.
    if (!dimensionless(x)) return error.UnitError;
    return UnitizedValue.init(std.math.atan(x.value), .{ .au = _rad, .ad = 1 }).toUnit(null, null, null, au);
}

/// Checks an argument of `ucos`, `usin`, or `utan`; null for a zero.
fn trigArg(x: anytype) UnitError!?f64 {
    // sometimes, non-UnitizedValues may find their way here.  Usually that's a
    // problem.  However, if it turns out to be zero, the unit doesn't matter,
    // and it's a degenerate solution anyways.  Just return the answer.
    if (comptime !isUval(@TypeOf(x))) {
        if (toF64(x) == 0) return null;
        return error.UnitError;
    }
    if (x.eq(0.0)) return null;
    // x should be an angle and only an angle.  Answer is always a scalar.
    if (x.td != 0 or x.dd != 0 or x.md != 0 or (x.ad != 0 and x.ad != 1)) return error.UnitError;
    return (try x.toUnit(null, null, null, _rad)).value;
}

pub fn ucos(x: anytype) UnitError!f64 {
    const r = try trigArg(x) orelse return 1.0;
    return @cos(r);
}

pub fn usin(x: anytype) UnitError!f64 {
    const r = try trigArg(x) orelse return 0.0;
    return @sin(r);
}

pub fn utan(x: anytype) UnitError!f64 {
    const r = try trigArg(x) orelse return 0.0;
    return @tan(r);
}

/// `atan2(y, x)` in angle unit `au`, of scalars or values whose units cancel.
pub fn uatan2(y: anytype, x: anytype, au: AngleUnits) UnitError!UnitizedValue {
    // the division of x and y should be dimensionless, so check that all the
    // dimensions are equal so that they cancel.  Or, if mixed with a float,
    // the UnitizedValue object should be dimensionless
    const yfloat = comptime !isUval(@TypeOf(y));
    const xfloat = comptime !isUval(@TypeOf(x));
    var yv: f64 = undefined;
    var xv: f64 = undefined;
    if (xfloat and yfloat) {
        yv = toF64(y);
        xv = toF64(x);
    } else if (xfloat) {
        if (!dimensionless(y)) return error.UnitError;
        yv = y.value;
        xv = toF64(x);
    } else if (yfloat) {
        if (!dimensionless(x)) return error.UnitError;
        xv = x.value;
        yv = toF64(y);
    } else {
        const xx, const yy = try x.unifyUnits(y, .{ .match_dims = true });
        xv = xx.value;
        yv = yy.value;
    }
    return UnitizedValue.init(std.math.atan2(yv, xv), .{ .au = _rad, .ad = 1 }).toUnit(null, null, null, au);
}

/// The exact sum of values in one set of dimensions, in the units of the
/// first.
pub fn ufsum(x: []const UnitizedValue) (UnitError || error{NoValues})!UnitizedValue {
    if (x.len == 0) return error.NoValues;
    const x0 = x[0];
    var y: Fsum = .{};
    var qq = x0;
    for (x) |z| {
        qq, const zz = try x0.unifyUnits(z, .{ .match_dims = true, .force_my_units = true });
        y.add(zz.value);
    }
    return .init(y.result(), qq.getUnitData());
}

pub fn umax(x: []const UnitizedValue) (UnitError || error{NoValues})!UnitizedValue {
    return extreme(x, .max);
}

pub fn umin(x: []const UnitizedValue) (UnitError || error{NoValues})!UnitizedValue {
    return extreme(x, .min);
}

fn extreme(x: []const UnitizedValue, comptime which: enum { max, min }) (UnitError || error{NoValues})!UnitizedValue {
    if (x.len == 0) return error.NoValues;
    const x0 = x[0];
    var y: f64 = undefined;
    var qq = x0;
    for (x, 0..) |z, i| {
        qq, const zz = try x0.unifyUnits(z, .{ .match_dims = true, .force_my_units = true });
        y = if (i == 0) zz.value else switch (which) {
            .max => @max(y, zz.value),
            .min => @min(y, zz.value),
        };
    }
    return .init(y, qq.getUnitData());
}

pub fn newTime(x: anytype, tu_: ?TimeUnits) UnitError!UnitizedValue {
    var tu = tu_;
    if (comptime isUval(@TypeOf(x))) {
        if (x.ad != 0 or x.dd != 0 or x.md != 0 or x.td != 1) return error.UnitError;
        tu = tu orelse x.tu;
        return .fromUval(x, tu orelse units.tu_default, null, null, null);
    }
    return .init(toF64(x), .{ .tu = tu orelse units.tu_default, .td = 1 });
}

pub fn newDist(x: anytype, du_: ?DistUnits) UnitError!UnitizedValue {
    var du = du_;
    if (comptime isUval(@TypeOf(x))) {
        if (x.ad != 0 or x.td != 0 or x.md != 0 or x.dd != 1) return error.UnitError;
        du = du orelse x.du;
        return .fromUval(x, null, du orelse units.du_default, null, null);
    }
    return .init(toF64(x), .{ .du = du orelse units.du_default, .dd = 1 });
}

pub fn newMass(x: anytype, mu_: ?MassUnits) UnitError!UnitizedValue {
    var mu = mu_;
    if (comptime isUval(@TypeOf(x))) {
        if (x.ad != 0 or x.dd != 0 or x.td != 0 or x.md != 1) return error.UnitError;
        mu = mu orelse x.mu;
        return .fromUval(x, null, null, mu orelse units.mu_default, null);
    }
    return .init(toF64(x), .{ .mu = mu orelse units.mu_default, .md = 1 });
}

pub fn newAngle(x: anytype, au_: ?AngleUnits) UnitError!UnitizedValue {
    var au = au_;
    var v: f64 = undefined;
    if (comptime isUval(@TypeOf(x))) {
        if (x.td != 0 or x.dd != 0 or x.md != 0 or (x.ad != 0 and x.ad != 1)) return error.UnitError;
        au = au orelse x.au;
        v = (try x.toUnit(null, null, null, au)).value;
    } else {
        v = toF64(x);
    }
    return .init(v, .{ .au = au orelse units.au_default, .ad = 1 });
}

pub fn newAngleDot(x: anytype, au_: ?AngleUnits, tu_: ?TimeUnits) UnitError!UnitizedValue {
    return newAngleRate(x, au_, tu_, -1);
}

pub fn newAngleDdot(x: anytype, au_: ?AngleUnits, tu_: ?TimeUnits) UnitError!UnitizedValue {
    return newAngleRate(x, au_, tu_, -2);
}

fn newAngleRate(x: anytype, au_: ?AngleUnits, tu_: ?TimeUnits, td: i32) UnitError!UnitizedValue {
    var au = au_;
    var tu = tu_;
    var v: f64 = undefined;
    if (comptime isUval(@TypeOf(x))) {
        if (x.dd != 0 or x.md != 0 or (x.ad != 0 and x.ad != 1) or x.td != td) return error.UnitError;
        au = au orelse x.au;
        tu = tu orelse x.tu;
        v = (try x.toUnit(tu, null, null, au)).value;
    } else {
        v = toF64(x);
    }
    return .init(v, .{ .au = au orelse units.au_default, .ad = 1, .tu = tu orelse units.tu_default, .td = td });
}

pub fn newVmag(x: anytype, du_: ?DistUnits, tu_: ?TimeUnits) UnitError!UnitizedValue {
    var du = du_;
    var tu = tu_;
    if (comptime isUval(@TypeOf(x))) {
        if (x.ad != 0 or x.md != 0 or x.dd != 1 or x.td != -1) return error.UnitError;
        du = du orelse x.du;
        tu = tu orelse x.tu;
        return .fromUval(x, tu orelse units.tu_default, du orelse units.du_default, null, null);
    }
    return .init(toF64(x), .{ .du = du orelse units.du_default, .dd = 1, .tu = tu orelse units.tu_default, .td = -1 });
}
