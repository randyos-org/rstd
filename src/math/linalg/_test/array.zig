//! Tests of `../array/__root__.zig`: shapes, and each view against the element it
//! should reach.

const std = @import("std");
const rstd = @import("rstd");
const array = rstd.math.linalg.array;

const testing = std.testing;
const Array = array.Array;
const Shape = array.Shape;
const ConstArrayView = array.ConstArrayView;

/// A `2 x 3 x 4` array holding each element's column-major index.
fn numbered() !Array(f64) {
    const a = try Array(f64).init(testing.allocator, &.{ 2, 3, 4 });
    for (a.data, 0..) |*x, i| x.* = @floatFromInt(i);
    return a;
}

fn index(i: usize, j: usize, k: usize) f64 {
    return @floatFromInt(i + 2 * j + 6 * k);
}

test "Array, Shape, broadcastShape" {
    var a = try Array(f64).init(testing.allocator, &.{ 2, 3, 4 });
    defer a.deinit(testing.allocator);
    try testing.expectEqual(24, a.data.len);
    const v = a.view();
    try testing.expectEqualSlices(isize, &.{ 1, 2, 6 }, v.strides[0..3]);
    try testing.expect(v.contiguous());
    const s = try array.broadcastShape(try .init(&.{ 2, 1, 4 }), try .init(&.{ 2, 3, 1 }));
    try testing.expectEqualSlices(usize, &.{ 2, 3, 4 }, s.dims[0..3]);
    try testing.expectError(error.RankMismatch, array.broadcastShape(try .init(&.{2}), try .init(&.{ 2, 1 })));
    try testing.expectError(error.DimensionMismatch, array.broadcastShape(try .init(&.{2}), try .init(&.{3})));
    try testing.expectEqual(48, @sizeOf(array.StaticArray(.{ 2, 3 }, f64)));
    try testing.expectError(error.RankTooHigh, Shape.init(&.{ 1, 1, 1, 1, 1, 1, 1, 1, 1 }));
}

test "slice: at, ranges, negative steps, errors" {
    var a = try numbered();
    defer a.deinit(testing.allocator);
    const v = a.view();
    // `v(2, 2:3, 1:2:4)` in MATLAB's terms, 0-based here
    const s = try v.slice(&.{ .{ .at = 1 }, .{ .range = .{ .start = 1, .end = 3 } }, .{ .range = .{ .start = 0, .end = 4, .step = 2 } } });
    try testing.expectEqualSlices(usize, &.{ 1, 2, 2 }, s.shape.dims[0..3]);
    for (0..2) |j| for (0..2) |k| try testing.expectEqual(index(1, 1 + j, 2 * k), s.at(&.{ 0, j, k }));
    // backward: `v(:, end:-1:1, end:-2:1)`
    const b = try v.slice(&.{ .all, .{ .range = .{ .start = 0, .end = 3, .step = -1 } }, .{ .range = .{ .start = 0, .end = 4, .step = -2 } } });
    try testing.expectEqualSlices(usize, &.{ 2, 3, 2 }, b.shape.dims[0..3]);
    for (0..2) |i| for (0..3) |j| for (0..2) |k| try testing.expectEqual(index(i, 2 - j, 3 - 2 * k), b.at(&.{ i, j, k }));
    // a slice of a slice
    const bb = try b.slice(&.{ .{ .at = 0 }, .{ .range = .{ .start = 1, .end = 3, .step = -1 } }, .all });
    for (0..2) |j| for (0..2) |k| try testing.expectEqual(index(0, j, 3 - 2 * k), bb.at(&.{ 0, j, k }));
    const empty = try v.slice(&.{ .all, .{ .range = .{ .start = 2, .end = 2 } }, .all });
    try testing.expectEqual(0, empty.shape.count());
    try testing.expectError(error.RankMismatch, v.slice(&.{.all}));
    try testing.expectError(error.IndexOutOfRange, v.slice(&.{ .{ .at = 2 }, .all, .all }));
    try testing.expectError(error.IndexOutOfRange, v.slice(&.{ .all, .{ .range = .{ .start = 1, .end = 4 } }, .all }));
    try testing.expectError(error.IndexOutOfRange, v.slice(&.{ .all, .{ .range = .{ .start = 2, .end = 1 } }, .all }));
    try testing.expectError(error.IndexOutOfRange, v.slice(&.{ .all, .{ .range = .{ .start = 0, .end = 3, .step = 0 } }, .all }));
}

test "permute and squeeze" {
    var a = try numbered();
    defer a.deinit(testing.allocator);
    const v = a.view();
    const p = try v.permute(&.{ 2, 0, 1 });
    try testing.expectEqualSlices(usize, &.{ 4, 2, 3 }, p.shape.dims[0..3]);
    for (0..2) |i| for (0..3) |j| for (0..4) |k| try testing.expectEqual(index(i, j, k), p.at(&.{ k, i, j }));
    try testing.expect(!p.contiguous());
    try testing.expectError(error.InvalidPermutation, v.permute(&.{ 0, 1 }));
    try testing.expectError(error.InvalidPermutation, v.permute(&.{ 0, 1, 1 }));
    try testing.expectError(error.InvalidPermutation, v.permute(&.{ 0, 1, 3 }));

    const row = try v.slice(&.{ .{ .at = 1 }, .all, .{ .at = 2 } });
    const q = row.squeeze();
    try testing.expectEqual(1, q.shape.rank);
    for (0..3) |j| try testing.expectEqual(index(1, j, 2), q.at(&.{j}));
    const one = (try v.slice(&.{ .{ .at = 1 }, .{ .at = 2 }, .{ .at = 3 } })).squeeze();
    try testing.expectEqual(0, one.shape.rank);
    try testing.expectEqual(index(1, 2, 3), one.at(&.{}));
}

test "reshape: contiguous views only" {
    var a = try numbered();
    defer a.deinit(testing.allocator);
    const v = a.view();
    const r = try v.reshape(&.{ 6, 4 });
    for (0..2) |i| for (0..3) |j| for (0..4) |k| try testing.expectEqual(index(i, j, k), r.at(&.{ i + 2 * j, k }));
    // the last two columns of the 6 x 4: contiguous, offset
    const tail = try r.slice(&.{ .all, .{ .range = .{ .start = 2, .end = 4 } } });
    const t = try tail.reshape(&.{12});
    for (0..12) |i| try testing.expectEqual(@as(f64, @floatFromInt(12 + i)), t.at(&.{i}));
    const lone = try v.slice(&.{ .{ .at = 1 }, .all, .all });
    try testing.expectError(error.NotContiguous, lone.reshape(&.{12}));
    // a dimension of 1 steps by anything
    const plane = try v.slice(&.{ .all, .all, .{ .at = 3 } });
    const pl = try plane.reshape(&.{ 3, 2 });
    for (0..6) |i| try testing.expectEqual(@as(f64, @floatFromInt(18 + i)), pl.at(&.{ i % 3, i / 3 }));
    try testing.expectError(error.CountMismatch, v.reshape(&.{ 5, 5 }));
    try testing.expectError(error.NotContiguous, (try v.permute(&.{ 1, 0, 2 })).reshape(&.{24}));
}

test "broadcastTo" {
    var a = try numbered();
    defer a.deinit(testing.allocator);
    const v = a.view();
    const col = try v.slice(&.{ .all, .{ .at = 1 }, .all });
    const wide = try col.broadcastTo(try .init(&.{ 2, 5, 4 }));
    try testing.expectEqual(0, wide.strides[1]);
    for (0..2) |i| for (0..5) |j| for (0..4) |k| try testing.expectEqual(index(i, 1, k), wide.at(&.{ i, j, k }));
    try testing.expectError(error.RankMismatch, col.broadcastTo(try .init(&.{ 2, 5 })));
    try testing.expectError(error.DimensionMismatch, col.broadcastTo(try .init(&.{ 3, 5, 4 })));
    try testing.expectError(error.DimensionMismatch, v.broadcastTo(try .init(&.{ 2, 1, 4 })));
}

test "asMatrix" {
    var a = try numbered();
    defer a.deinit(testing.allocator);
    const v = a.view();
    try testing.expectError(error.RankMismatch, v.asMatrix());
    const plane = (try v.slice(&.{ .all, .all, .{ .at = 2 } })).squeeze();
    const m = try plane.asMatrix();
    try testing.expectEqual(2, m.ld);
    for (0..2) |i| for (0..3) |j| try testing.expectEqual(index(i, j, 2), m.at(i, j));
    // every other column of the 6 x 4: an ld of 12
    const r = try v.reshape(&.{ 6, 4 });
    const skip = try r.slice(&.{ .{ .range = .{ .start = 1, .end = 5 } }, .{ .range = .{ .start = 1, .end = 4, .step = 2 } } });
    const ms = try skip.asMatrix();
    try testing.expectEqual(12, ms.ld);
    for (0..4) |i| for (0..2) |j| try testing.expectEqual(@as(f64, @floatFromInt(1 + i + 6 * (1 + 2 * j))), ms.at(i, j));
    try testing.expectError(error.NotColumnMajor, (try r.permute(&.{ 1, 0 })).asMatrix());
    try testing.expectError(error.NotColumnMajor, (try r.slice(&.{ .{ .range = .{ .start = 0, .end = 6, .step = 2 } }, .all })).asMatrix());
    try testing.expectError(error.NotColumnMajor, (try r.slice(&.{ .all, .{ .range = .{ .start = 0, .end = 4, .step = -1 } } })).asMatrix());
    // read-only views give read-only matrices
    const c: ConstArrayView(f64) = .{ .data = r.data, .shape = r.shape, .strides = r.strides };
    const mc = try c.asMatrix();
    try testing.expectEqual(index(1, 2, 3), mc.at(1 + 2 * 2, 3));
}
