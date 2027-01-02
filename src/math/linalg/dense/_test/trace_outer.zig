//! Tests: `trace`, `logDet`, `cross` and `outer`.

const std = @import("std");
const rstd = @import("rstd");
const matrix = rstd.math.linalg.matrix;
const dense = @import("../__root__.zig");

const testing = std.testing;
const C64 = std.math.Complex(f64);

test "trace: in order, complex, NotSquare" {
    const a = [_]f64{ 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    try testing.expectEqual(15, try dense.trace(try matrix.ConstView(f64).init(&a, 3, 3, 3)));
    // the same bits as `linalg.matrix.trace`
    var s: matrix.StaticMat(3, 3, f64) = undefined;
    for (0..3) |j| for (0..3) |i| {
        s.data[j][i] = a[i + 3 * j] * 0.1;
    };
    var b: [9]f64 = undefined;
    for (&b, a) |*v, x| v.* = x * 0.1;
    try testing.expectEqual(matrix.trace(s), try dense.trace(try matrix.ConstView(f64).init(&b, 3, 3, 3)));
    const z = [_]C64{ .init(1, 1), .init(0, 0), .init(0, 0), .init(2, -3) };
    const t = try dense.trace(try matrix.ConstView(C64).init(&z, 2, 2, 2));
    try testing.expect(t.re == 3 and t.im == -2);
    try testing.expectError(error.NotSquare, dense.trace(try matrix.ConstView(f64).init(&a, 3, 2, 3)));
    try testing.expectEqual(0, try dense.trace(try matrix.ConstView(f64).init(&.{}, 0, 0, 1)));
}

test "logDet: slogdet's sign and log, past the float range, singular, complex" {
    const al = testing.allocator;
    const io = testing.io;
    // det [[0 1] [2 3]] = -2
    const a = [_]f64{ 0, 2, 1, 3 };
    const d = try dense.logDet(al, io, try matrix.ConstView(f64).init(&a, 2, 2, 2));
    try testing.expectEqual(-1, d.sign);
    try testing.expectApproxEqRel(@log(2.0), d.log_abs, 1e-15);
    // 1e10 times the 50 by 50 identity: det 1e500 overflows, its log does not
    const n = 50;
    const big = try matrix.Mat(f64).zeros(al, n, n);
    defer big.deinit(al);
    for (0..n) |i| big.data[i + i * n] = 1e10;
    try testing.expect(std.math.isInf(try dense.det(al, io, big)));
    const g = try dense.logDet(al, io, big);
    try testing.expectEqual(1, g.sign);
    try testing.expectApproxEqRel(500 * @log(10.0), g.log_abs, 1e-14);
    const sing = [_]f64{ 1, 2, 2, 4 };
    const s = try dense.logDet(al, io, try matrix.ConstView(f64).init(&sing, 2, 2, 2));
    try testing.expect(s.sign == 0 and s.log_abs == -std.math.inf(f64));
    // det [[i 0] [0 2]] = 2i: sign i, log 2
    const z = [_]C64{ .init(0, 1), .init(0, 0), .init(0, 0), .init(2, 0) };
    const c = try dense.logDet(al, io, try matrix.ConstView(C64).init(&z, 2, 2, 2));
    try testing.expectApproxEqAbs(0, c.sign.re, 1e-15);
    try testing.expectApproxEqAbs(1, c.sign.im, 1e-15);
    try testing.expectApproxEqRel(@log(2.0), c.log_abs, 1e-15);
    const e = try dense.logDet(al, io, try matrix.ConstView(f64).init(&.{}, 0, 0, 1));
    try testing.expect(e.sign == 1 and e.log_abs == 0);
    try testing.expectError(error.NotSquare, dense.logDet(al, io, try matrix.ConstView(f64).init(&a, 1, 2, 1)));
}

test "cross, outer: hand values, linalg.vector and linalg.matrix bits, errors" {
    const al = testing.allocator;
    const x = [_]f64{ 1, 2, 3 };
    const y = [_]f64{ 4, 5, 6 };
    try testing.expectEqual([3]f64{ -3, 6, -3 }, try dense.cross(&x, &y));
    const vector = @import("../../vector/__root__.zig");
    const v = vector.cross(@Vector(3, f64){ 0.1, 0.2, 0.3 }, @Vector(3, f64){ 0.7, -0.5, 0.9 });
    const w = try dense.cross(&[_]f64{ 0.1, 0.2, 0.3 }, &[_]f64{ 0.7, -0.5, 0.9 });
    inline for (0..3) |i| try testing.expectEqual(v[i], w[i]);
    try testing.expectError(error.DimensionMismatch, dense.cross(x[0..2], y[0..2]));
    const o = try dense.outer(al, &x, y[0..2]);
    defer o.deinit(al);
    try testing.expectEqualSlices(f64, &.{ 4, 8, 12, 5, 10, 15 }, o.data);
    const za = [_]C64{ .init(1, 1), .init(0, 2) };
    const zb = [_]C64{.init(3, -1)};
    const zo = try dense.outer(al, &za, &zb);
    defer zo.deinit(al);
    // (1 + i)(3 + i) = 2 + 4i, 2i (3 + i) = -2 + 6i
    try testing.expect(zo.data[0].re == 2 and zo.data[0].im == 4 and zo.data[1].re == -2 and zo.data[1].im == 6);
    const mo = matrix.outer(@Vector(2, f64){ 0.3, 0.7 }, @Vector(3, f64){ 0.1, -0.2, 0.9 });
    const doo = try dense.outer(al, &[_]f64{ 0.3, 0.7 }, &[_]f64{ 0.1, -0.2, 0.9 });
    defer doo.deinit(al);
    for (0..3) |j| for (0..2) |i| try testing.expectEqual(mo.data[j][i], doo.at(i, j));
}
