//! Tests: `sumWith`, `dotWith` and `normWith`.

const std = @import("std");
const dense = @import("../__root__.zig");

const testing = std.testing;
const C64 = std.math.Complex(f64);

fn bits(v: f64) u64 {
    return @bitCast(v);
}

test "sumWith, dotWith, normWith: .plain is the plain function's bits, fixed and BLAS lengths" {
    const io = testing.io;
    var x: [300]f64 = undefined;
    var y: [300]f64 = undefined;
    var prng: std.Random.DefaultPrng = .init(3);
    for (&x, &y) |*a, *b| {
        a.* = prng.random().float(f64) - 0.5;
        b.* = prng.random().float(f64) * 3;
    }
    for ([_]usize{ 3, 4, 17, 300 }) |n| {
        try testing.expectEqual(bits(try dense.sum(io, x[0..n])), bits(try dense.sumWith(io, x[0..n], .{})));
        try testing.expectEqual(bits(try dense.dot(io, x[0..n], y[0..n])), bits(try dense.dotWith(io, x[0..n], y[0..n], .{})));
        try testing.expectEqual(bits(try dense.norm(io, x[0..n])), bits(try dense.normWith(io, x[0..n], .{})));
        // the other modes stay near
        for ([_]@FieldType(dense.ReductionOptions, "summation"){ .compensated, .reproducible, .fast }) |s| {
            const o: dense.ReductionOptions = .{ .summation = s };
            try testing.expectApproxEqAbs(try dense.sum(io, x[0..n]), try dense.sumWith(io, x[0..n], o), 1e-12);
            try testing.expectApproxEqAbs(try dense.dot(io, x[0..n], y[0..n]), try dense.dotWith(io, x[0..n], y[0..n], o), 1e-12);
            try testing.expectApproxEqRel(try dense.norm(io, x[0..n]), try dense.normWith(io, x[0..n], o), 1e-12);
        }
    }
}

test "sumWith, dotWith: compensated sums cancel exactly; complex; errors" {
    const io = testing.io;
    const hard = [_]f64{ 1e16, 1, -1e16, 1 };
    try testing.expectEqual(2, try dense.sumWith(io, &hard, .{ .summation = .compensated }));
    try testing.expectEqual(2, try dense.sumWith(io, &hard, .{ .summation = .reproducible }));
    const ones = [_]f64{ 1, 1, 1, 1 };
    try testing.expectEqual(2, try dense.dotWith(io, &hard, &ones, .{ .summation = .compensated }));
    const z = [_]C64{ .init(1, 2), .init(3, -1) };
    const w = [_]C64{ .init(0, 1), .init(2, 2) };
    // conj(1 + 2i) i + conj(3 - i)(2 + 2i) = (2 + i) + (4 + 8i)
    const d = try dense.dotWith(io, &z, &w, .{ .summation = .compensated });
    try testing.expect(d.re == 6 and d.im == 9);
    const s = try dense.sumWith(io, &z, .{ .summation = .compensated });
    try testing.expect(s.re == 4 and s.im == 1);
    try testing.expectEqual(0, try dense.sumWith(io, hard[0..0], .{ .summation = .compensated }));
    try testing.expectError(error.DimensionMismatch, dense.dotWith(io, &hard, ones[0..3], .{ .summation = .compensated }));
}

test "normWith: past the range of the squares, nrm2's scaled answer" {
    const io = testing.io;
    const o: dense.ReductionOptions = .{ .summation = .compensated };
    const big = [_]f64{ 3e200, 4e200 };
    try testing.expectApproxEqRel(5e200, try dense.normWith(io, &big, o), 1e-15);
    const tiny = [_]f64{ 3e-200, 4e-200 };
    try testing.expectApproxEqRel(5e-200, try dense.normWith(io, &tiny, o), 1e-15);
    try testing.expectEqual(0, try dense.normWith(io, &[_]f64{ 0, 0 }, o));
    try testing.expectEqual(5, try dense.normWith(io, &[_]C64{.init(3, 4)}, o));
}

test "normWith: NaN and infinite elements as norm's" {
    const io = testing.io;
    const o: dense.ReductionOptions = .{ .summation = .reproducible };
    try testing.expect(std.math.isNan(try dense.normWith(io, &[_]f64{ 1, std.math.nan(f64) }, o)));
    try testing.expect(std.math.isInf(try dense.normWith(io, &[_]f64{ 1, std.math.inf(f64) }, o)));
}
