const std = @import("std");
const rstd = @import("rstd");
const units = rstd.units;

const Uval = units.Uval;
const testing = std.testing;

fn expectStr(expected: []const u8, x: Uval) !void {
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try x.format(&w);
    try testing.expectEqualStrings(expected, w.buffered());
}

fn expectUnitstr(expected: []const u8, x: Uval) !void {
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try x.unitstr(&w);
    try testing.expectEqualStrings(expected, w.buffered());
}

test "units: a velocity prints with its units" {
    try expectStr("6 [cm/s]", .init(6, .{ .du = .cm, .dd = 1, .tu = .s, .td = -1 }));
    try expectStr("1.23 [nmi^3/cy^2]", .init(1.23, .{ .du = .nmi, .dd = 3, .tu = .cy, .td = -2 }));
    try expectUnitstr("deg^2 km/kg/s^2", .init(1, .{ .du = .km, .dd = 1, .mu = .kg, .md = -1, .tu = .s, .td = -2, .au = .deg, .ad = 2 }));
}

test "units: mu over r in au gives km^2/s^2, and its root km/s" {
    const rx: Uval = .init(3.692317129211697e-05, .{ .du = .au, .dd = 1 });
    const ry: Uval = .init(2.131760288483839e-05, .{ .du = .au, .dd = 1 });
    const rz: Uval = .init(7.384634258423391e-05, .{ .du = .au, .dd = 1 });
    const r2 = try (try (try rx.mul(rx)).add(try ry.mul(ry))).add(try rz.mul(rz));
    const r = try r2.sqrt();
    try testing.expectEqual(8.527041153935355e-05, r.value);
    const mu: Uval = .init(398600.4356, .{ .du = .km, .dd = 3, .tu = .s, .td = -2 });
    const q = try mu.div(r);
    try testing.expectEqual(31.24740798879171, q.value);
    try expectUnitstr("km^2/s^2", q);
    const v = try q.sqrt();
    try testing.expectEqual(5.589938102411485, v.value);
    try expectUnitstr("km/s", v);
}

test "units: nmi/h to nmi/s" {
    const vx: Uval = .init(9605.953778776995, .{ .du = .nmi, .dd = 1, .tu = .h, .td = -1 });
    const s = try vx.toUnit(.s, null, null, null);
    try testing.expectEqual(2.6683204941047207, s.value);
    try expectUnitstr("nmi/s", s);
}

test "units: an angle times a distance is a distance" {
    const a: Uval = .init(30, .{ .au = .deg, .ad = 1 });
    const d: Uval = .init(2, .{ .du = .km, .dd = 1 });
    try expectStr("1.0471975511965976 [km]", try a.mul(d));
    try expectStr("3.8197186342054885 [km]", try d.div(a));
}

test "units: sums, comparisons, and powers in common units" {
    const km: Uval = .init(1, .{ .du = .km, .dd = 1 });
    try expectStr("1.5 [km]", try km.add(Uval.init(500, .{ .du = .m, .dd = 1 })));
    try testing.expect(try km.lt(Uval.init(1001, .{ .du = .m, .dd = 1 })));
    try testing.expect(!km.eq(Uval.init(1, .{ .tu = .s, .td = 1 })));
    try testing.expectError(error.UnitError, km.add(Uval.init(1, .{ .tu = .s, .td = 1 })));
    try testing.expectError(error.UnitError, km.add(1));
    try testing.expectEqual(km, try km.add(0));
    const cube = try Uval.init(8, .{ .du = .m, .dd = 3 }).pow(1.0 / 3.0);
    try testing.expectApproxEqRel(2.0, cube.value, 1e-15);
    try expectUnitstr("m", cube);
    try testing.expectError(error.UnitError, km.pow(0.5));
}

test "units: division, remainders, and rounding" {
    const q, const r = try Uval.init(7, .{ .tu = .s, .td = 1 }).divmod(2);
    try expectStr("3 [s]", q);
    try expectStr("1 [s]", r);
    try expectStr("2 [s]", Uval.init(2.5, .{ .tu = .s, .td = 1 }).round(null));
    try expectStr("4 [s]", Uval.init(3.5, .{ .tu = .s, .td = 1 }).round(null));
    try testing.expectEqual(172800.0, try Uval.init(2, .{ .tu = .d, .td = 1 }).asSec());
}

test "units: angles wrap to a revolution" {
    const a: Uval = .init(370, .{ .au = .deg, .ad = 1 });
    try expectStr("10 [deg]", try a.wrapAngles(true));
    try expectStr("10 [deg]", try a.wrapAngles(false));
    try expectStr("170 [deg]", try Uval.init(-190, .{ .au = .deg, .ad = 1 }).wrapAngles(false));
}

test "units: trig functions take and give angles" {
    try testing.expectEqual(0.5000000000000001, try units.ucos(Uval.init(60, .{ .au = .deg, .ad = 1 })));
    try testing.expectEqual(1.0, try units.ucos(0.0));
    try testing.expectError(error.UnitError, units.usin(Uval.init(1, .{ .du = .km, .dd = 1 })));
    const km: Uval = .init(1, .{ .du = .km, .dd = 1 });
    try expectStr("45 [deg]", try units.uatan2(km, Uval.init(1000, .{ .du = .m, .dd = 1 }), .deg));
    try testing.expectError(error.UnitError, units.uatan2(km, 1.0, .deg));
}

test "units: fsum, max, and constructors" {
    const xs = [_]Uval{ .init(1, .{ .du = .km, .dd = 1 }), .init(1e-3, .{ .du = .m, .dd = 1 }), .init(1, .{ .du = .ft, .dd = 1 }) };
    try expectStr("1.0003058 [km]", try units.ufsum(&xs));
    const ys = [_]Uval{ .init(1, .{ .du = .km, .dd = 1 }), .init(1001, .{ .du = .m, .dd = 1 }) };
    try expectStr("1.0010000000000001 [km]", try units.umax(&ys));
    try testing.expectError(error.NoValues, units.umin(&.{}));
    // a value given a new unit is converted, not only relabeled
    try expectStr("120 [m]", try units.newTime(Uval.init(2, .{ .tu = .h, .td = 1 }), .m));
    try expectStr("5 [s]", try units.newTime(5, null));
    try expectStr("3.141592653589793 [rad]", try units.newAngle(Uval.init(std.math.pi, .{ .au = .rad, .ad = 1 }), null));
    try testing.expectError(error.UnitError, units.newDist(Uval.init(1, .{ .tu = .s, .td = 1 }), null));
}

test "units: constants" {
    try expectStr("9.80665 [m/s^2]", units.g0);
    try expectStr("299792.458 [km/s]", units.clight);
    try testing.expectEqual(6.67428e-20, units.G.value);
    try expectUnitstr("km^3/kg/s^2", units.G);
}
