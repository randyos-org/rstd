//! A value with units: a time, distance, mass, and angle unit, each with an
//! integer power (`td`, `dd`, `md`, `ad`). Arithmetic converts operands to
//! common units first (`unifyUnits`); a unit is null where its power is 0.

const std = @import("std");
const rstd = @import("rstd");
const units = rstd.units;
const convert = @import("convert.zig");

const UnitError = units.UnitError;
const TimeUnits = units.TimeUnits;
const DistUnits = units.DistUnits;
const MassUnits = units.MassUnits;
const AngleUnits = units.AngleUnits;
const _rad = AngleUnits.rad;
const _rev = AngleUnits.rev;

/// The unit data of a value: each unit and its power.
pub const Units = struct {
    tu: ?TimeUnits = null,
    td: i32 = 0,
    du: ?DistUnits = null,
    dd: i32 = 0,
    mu: ?MassUnits = null,
    md: i32 = 0,
    au: ?AngleUnits = null,
    ad: i32 = 0,
};

pub const UnifyOptions = struct {
    reduce_angle: bool = false,
    match_dims: bool = false,
    force_defaults: bool = false,
    force_my_units: bool = false,
};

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

/// A scalar 0, which adds to and compares with any dimensions.
fn isZero(other: anytype) bool {
    if (comptime isUval(@TypeOf(other))) return false;
    return toF64(other) == 0;
}

fn asUval(other: anytype) UnitizedValue {
    if (comptime isUval(@TypeOf(other))) return other;
    return .init(toF64(other), .{});
}

/// `a*b`, where `a` is a scalar or a `UnitizedValue`.
fn mulAny(a: anytype, b: UnitizedValue) UnitError!UnitizedValue {
    if (comptime isUval(@TypeOf(a))) return a.mul(b);
    return b.mul(a);
}

/// Rounds halves to even.
fn roundHalfEven(x: f64) f64 {
    if (@abs(x - @trunc(x)) == 0.5) return 2 * @round(x / 2);
    return @round(x);
}

/// Equal within a relative tolerance of 1e-9.
fn isclose(a: f64, b: f64) bool {
    return std.math.approxEqRel(f64, a, b, 1e-9);
}

pub const UnitizedValue = struct {
    value: f64,
    tu: ?TimeUnits = null,
    td: i32 = 0,
    du: ?DistUnits = null,
    dd: i32 = 0,
    mu: ?MassUnits = null,
    md: i32 = 0,
    au: ?AngleUnits = null,
    ad: i32 = 0,

    /// `v` in the units given; a dimension with a power and no unit takes
    /// the default unit, and one with power 0 drops its unit.
    pub fn init(v: f64, u: Units) UnitizedValue {
        return .{
            .value = v,
            .tu = if (u.td != 0) u.tu orelse units.tu_default else null,
            .td = u.td,
            .du = if (u.dd != 0) u.du orelse units.du_default else null,
            .dd = u.dd,
            .mu = if (u.md != 0) u.mu orelse units.mu_default else null,
            .md = u.md,
            .au = if (u.ad != 0) u.au orelse units.au_default else null,
            .ad = u.ad,
        };
    }

    /// A copy of `x`, converted to each unit given.
    pub fn fromUval(x: UnitizedValue, tu: ?TimeUnits, du: ?DistUnits, mu: ?MassUnits, au: ?AngleUnits) UnitError!UnitizedValue {
        var y = x;
        if (tu != null or du != null or mu != null or au != null) y = try x.toUnit(tu, du, mu, au);
        return .init(y.value, y.getUnitData());
    }

    pub fn getUnitData(self: UnitizedValue) Units {
        return .{ .tu = self.tu, .td = self.td, .du = self.du, .dd = self.dd, .mu = self.mu, .md = self.md, .au = self.au, .ad = self.ad };
    }

    pub fn timeunit(self: UnitizedValue) ?TimeUnits {
        return self.tu;
    }

    pub fn distunit(self: UnitizedValue) ?DistUnits {
        return self.du;
    }

    pub fn massunit(self: UnitizedValue) ?MassUnits {
        return self.mu;
    }

    pub fn angleunit(self: UnitizedValue) ?AngleUnits {
        return self.au;
    }

    const Dim = struct { d: i32, name: []const u8 };

    fn dimName(u: anytype) []const u8 {
        return if (u) |x| @tagName(x) else "";
    }

    fn writeDim(w: *std.Io.Writer, x: Dim) std.Io.Writer.Error!void {
        try w.writeAll(x.name);
        if (@abs(x.d) > 1) try w.print("^{d}", .{@abs(x.d)});
    }

    /// The units as `deg km/s^2`: the positive powers, then the negative.
    pub fn unitstr(self: UnitizedValue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const dims = [_]Dim{
            .{ .d = self.ad, .name = dimName(self.au) },
            .{ .d = self.md, .name = dimName(self.mu) },
            .{ .d = self.dd, .name = dimName(self.du) },
            .{ .d = self.td, .name = dimName(self.tu) },
        };
        var first = true;
        for (dims) |x| if (x.d > 0) {
            if (!first) try w.writeByte(' ');
            first = false;
            try writeDim(w, x);
        };
        for (dims) |x| if (x.d < 0) {
            try w.writeByte('/');
            try writeDim(w, x);
        };
    }

    pub fn format(self: UnitizedValue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d} [", .{self.value});
        try self.unitstr(w);
        try w.writeByte(']');
    }

    pub const unifyUnits = convert.unifyUnits;
    pub const toUnit = convert.toUnit;

    pub fn sqrt(self: UnitizedValue) UnitError!UnitizedValue {
        var u = self.getUnitData();
        if (@rem(u.td, 2) != 0 or @rem(u.dd, 2) != 0 or @rem(u.md, 2) != 0 or @rem(u.ad, 2) != 0) return error.UnitError;
        u.td = @divExact(u.td, 2);
        u.dd = @divExact(u.dd, 2);
        u.md = @divExact(u.md, 2);
        u.ad = @divExact(u.ad, 2);
        return .init(@sqrt(self.value), u);
    }

    pub fn log(self: UnitizedValue) f64 {
        // log returns the exponent, for which deriving units is tricky.
        // we just give up on this one.  Assume you want the current units,
        // so that means we can use the raw value.
        return @log(self.value);
    }

    pub fn isTrue(self: UnitizedValue) bool {
        return self.value != 0;
    }

    pub fn add(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        if (isZero(other)) return self;
        const me, const o = try self.unifyUnits(asUval(other), .{ .match_dims = true });
        return .init(me.value + o.value, me.getUnitData());
    }

    pub fn sub(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        if (isZero(other)) return self;
        const me, const o = try self.unifyUnits(asUval(other), .{ .match_dims = true });
        return .init(me.value - o.value, me.getUnitData());
    }

    /// `other - self`.
    pub fn rsub(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        if (isZero(other)) return self.neg();
        const me, const o = try self.unifyUnits(asUval(other), .{ .match_dims = true });
        return .init(o.value - me.value, me.getUnitData());
    }

    pub fn mul(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        if (comptime !isUval(@TypeOf(other))) return .init(self.value * toF64(other), self.getUnitData());
        const me, const o = try self.unifyUnits(other, .{ .reduce_angle = true });
        return .init(me.value * o.value, .{
            .tu = me.tu orelse o.tu,
            .td = me.td + o.td,
            .du = me.du orelse o.du,
            .dd = me.dd + o.dd,
            .mu = me.mu orelse o.mu,
            .md = me.md + o.md,
            .au = me.au orelse o.au,
            .ad = me.ad + o.ad,
        });
    }

    pub fn div(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        if (comptime !isUval(@TypeOf(other))) return .init(self.value / toF64(other), self.getUnitData());
        const me, const o = try self.unifyUnits(other, .{ .reduce_angle = true });
        return .init(me.value / o.value, .{
            .tu = me.tu orelse o.tu,
            .td = me.td - o.td,
            .du = me.du orelse o.du,
            .dd = me.dd - o.dd,
            .mu = me.mu orelse o.mu,
            .md = me.md - o.md,
            .au = me.au orelse o.au,
            .ad = me.ad - o.ad,
        });
    }

    /// `other / self`, for a scalar `other`.
    pub fn rdiv(self: UnitizedValue, other: anytype) UnitizedValue {
        var u = self.getUnitData();
        u.td *= -1;
        u.dd *= -1;
        u.md *= -1;
        u.ad *= -1;
        return .init(toF64(other) / self.value, u);
    }

    pub fn lt(self: UnitizedValue, other: anytype) UnitError!bool {
        if (isZero(other)) return self.value < 0;
        const me, const o = try self.unifyUnits(asUval(other), .{ .match_dims = true });
        return me.value < o.value;
    }

    pub fn le(self: UnitizedValue, other: anytype) UnitError!bool {
        if (isZero(other)) return self.value <= 0;
        const me, const o = try self.unifyUnits(asUval(other), .{ .match_dims = true });
        return me.value <= o.value;
    }

    /// False, not an error, where the dimensions differ.
    pub fn eq(self: UnitizedValue, other: anytype) bool {
        if (isZero(other)) return self.value == 0;
        const me, const o = self.unifyUnits(asUval(other), .{ .match_dims = true }) catch return false;
        return me.value == o.value;
    }

    pub fn gt(self: UnitizedValue, other: anytype) UnitError!bool {
        if (isZero(other)) return self.value > 0;
        const me, const o = try self.unifyUnits(asUval(other), .{ .match_dims = true });
        return me.value > o.value;
    }

    pub fn ge(self: UnitizedValue, other: anytype) UnitError!bool {
        if (isZero(other)) return self.value >= 0;
        const me, const o = try self.unifyUnits(asUval(other), .{ .match_dims = true });
        return me.value >= o.value;
    }

    pub fn abs(self: UnitizedValue) UnitizedValue {
        return .init(@abs(self.value), self.getUnitData());
    }

    /// Halves to even; `ndigits` scales by a power
    /// of 10 first.
    pub fn round(self: UnitizedValue, ndigits: ?i32) UnitizedValue {
        const v = if (ndigits) |n| blk: {
            const p = std.math.pow(f64, 10, @floatFromInt(n));
            break :blk roundHalfEven(self.value * p) / p;
        } else roundHalfEven(self.value);
        return .init(v, self.getUnitData());
    }

    pub fn trunc(self: UnitizedValue) UnitizedValue {
        return .init(@trunc(self.value), self.getUnitData());
    }

    pub fn floor(self: UnitizedValue) UnitizedValue {
        return .init(@floor(self.value), self.getUnitData());
    }

    pub fn ceil(self: UnitizedValue) UnitizedValue {
        return .init(@ceil(self.value), self.getUnitData());
    }

    pub fn neg(self: UnitizedValue) UnitizedValue {
        return .init(-self.value, self.getUnitData());
    }

    pub fn floordiv(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        const x = try self.div(other);
        return .init(@floor(x.value), x.getUnitData());
    }

    /// `other // self`.
    pub fn rfloordiv(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        const x = if (comptime isUval(@TypeOf(other))) try other.div(self) else self.rdiv(other);
        return .init(@floor(x.value), x.getUnitData());
    }

    pub fn mod(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        return self.sub(try mulAny(other, try self.floordiv(other)));
    }

    /// `other % self`; a scalar `other` takes the units of the quotient
    /// times `self`.
    pub fn rmod(self: UnitizedValue, other: anytype) UnitError!UnitizedValue {
        const x = try self.mul(try self.rfloordiv(other));
        const o: UnitizedValue = if (comptime isUval(@TypeOf(other))) other else .init(toF64(other), x.getUnitData());
        return o.sub(x);
    }

    pub fn divmod(self: UnitizedValue, other: anytype) UnitError!struct { UnitizedValue, UnitizedValue } {
        const q = try self.floordiv(other);
        return .{ q, try self.sub(try mulAny(other, q)) };
    }

    /// `divmod(other, self)`.
    pub fn rdivmod(self: UnitizedValue, other: anytype) UnitError!struct { UnitizedValue, UnitizedValue } {
        const q = try self.rfloordiv(other);
        const x = try self.mul(q);
        const o: UnitizedValue = if (comptime isUval(@TypeOf(other))) other else .init(toF64(other), x.getUnitData());
        return .{ q, try o.sub(x) };
    }

    /// `self` to the power `other`; each power of the units must come out
    /// whole.
    pub fn pow(self: UnitizedValue, other: f64) UnitError!UnitizedValue {
        if (other == 1) return self;
        if (other == 0) return .init(1, .{});
        if (other == 2) return self.mul(self);
        if (other == 0.5) return self.sqrt();
        const u = self.getUnitData();
        const td = @as(f64, @floatFromInt(u.td)) * other;
        const dd = @as(f64, @floatFromInt(u.dd)) * other;
        const md = @as(f64, @floatFromInt(u.md)) * other;
        const ad = @as(f64, @floatFromInt(u.ad)) * other;
        const rtd = @round(td);
        const rdd = @round(dd);
        const rmd = @round(md);
        const rad = @round(ad);
        if (!(isclose(td, rtd) and isclose(dd, rdd) and isclose(md, rmd) and isclose(ad, rad))) return error.UnitError;
        return .init(std.math.pow(f64, self.value, other), .{
            .tu = u.tu,
            .td = @intFromFloat(rtd),
            .du = u.du,
            .dd = @intFromFloat(rdd),
            .mu = u.mu,
            .md = @intFromFloat(rmd),
            .au = u.au,
            .ad = @intFromFloat(rad),
        });
    }

    pub fn asSec(self: UnitizedValue) UnitError!f64 {
        // this convenience method only makes sense for times, so error for
        // anything else:
        if (self.ad != 0 or self.dd != 0 or self.md != 0 or self.td != 1) return error.UnitError;
        return self.value * self.tu.?.value();
    }

    pub fn angleAsRatio(self: UnitizedValue) UnitError!UnitizedValue {
        if (self.ad != 1) return error.UnitError;
        var u = self.getUnitData();
        u.au = _rad;
        u.ad = 0;
        return .init(units.toOutAngleUnits(self.value, _rad, self.au.?), u);
    }

    /// The angle in `[-half, half)` of a revolution, or `[0, 1)` of one with
    /// `modrev`.
    pub fn wrapAngles(self: UnitizedValue, modrev: bool) UnitError!UnitizedValue {
        if (self.ad != 0 and self.ad != 1) return error.UnitError;
        const au = self.au orelse return error.UnitError;
        const fullrev = _rev.value() / au.value();
        if (modrev) return self.mod(fullrev);
        const halfrev = UnitizedValue.init(fullrev / 2, self.getUnitData());
        return (try (try self.add(halfrev)).mod(fullrev)).sub(halfrev);
    }

    /// `self` with the sign of `other`.
    pub fn useSign(self: UnitizedValue, other: anytype) UnitizedValue {
        const self_pos = self.value >= 0;
        const other_pos = if (comptime isUval(@TypeOf(other))) other.value >= 0 else toF64(other) >= 0;
        if (self_pos == other_pos) return self;
        return self.neg();
    }
};
