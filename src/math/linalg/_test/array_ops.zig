//! Tests of `../array/`: the iterator, copies, element-wise operations and
//! reductions along a dimension, on views sliced, reversed, permuted and
//! broadcast.

const std = @import("std");
const rstd = @import("rstd");
const array = rstd.math.linalg.array;
const check = @import("../../kernels/blas/_test/check.zig");

const testing = std.testing;
const al = testing.allocator;
const Array = array.Array;
const ConstArrayView = array.ConstArrayView;
const C64 = std.math.Complex(f64);

/// An array of `dims` holding each element's column-major index.
fn numbered(dims: []const usize) !Array(f64) {
    const a = try Array(f64).init(al, dims);
    for (a.data, 0..) |*x, i| x.* = @floatFromInt(i);
    return a;
}

fn constView(v: anytype) ConstArrayView(array.Elem(@TypeOf(v))) {
    return .{ .data = v.data, .shape = v.shape, .strides = v.strides, .offset = v.offset };
}

test "Iterator: column-major over a permuted, reversed view" {
    var a = try numbered(&.{ 2, 3, 4 });
    defer a.deinit(al);
    const v = try (try a.view().permute(&.{ 2, 0, 1 })).slice(&.{ .{ .range = .{ .start = 0, .end = 4, .step = -1 } }, .all, .all });
    var it = array.Iterator(1).init(v.shape, .{array.Layout.of(v)});
    var count: usize = 0;
    for (0..3) |j| for (0..2) |i| for (0..4) |k| {
        const at = it.next().?;
        try testing.expectEqual(v.at(&.{ k, i, j }), v.data[at[0]]);
        count += 1;
    };
    try testing.expectEqual(null, it.next());
    try testing.expectEqual(24, count);
}

test "copy: contiguous, the view's elements" {
    var a = try numbered(&.{ 2, 3, 4 });
    defer a.deinit(al);
    const v = try (try a.view().permute(&.{ 1, 2, 0 })).slice(&.{ .all, .{ .range = .{ .start = 1, .end = 4, .step = 2 } }, .all });
    var c = try array.copy(al, v);
    defer c.deinit(al);
    try testing.expectEqualSlices(usize, v.shape.dims[0..3], c.shape.dims[0..3]);
    const cv = c.view();
    try testing.expect(cv.contiguous());
    for (0..3) |i| for (0..2) |j| for (0..2) |k| try testing.expectEqual(v.at(&.{ i, j, k }), cv.at(&.{ i, j, k }));
}

fn twice(x: f64) f64 {
    return 2 * x;
}

fn plus(x: f64, y: f64) f64 {
    return x + y;
}

test "map and zip: broadcast operands" {
    var col = try numbered(&.{ 2, 1 });
    defer col.deinit(al);
    var row = try numbered(&.{ 1, 3 });
    defer row.deinit(al);
    var out = try Array(f64).init(al, &.{ 2, 3 });
    defer out.deinit(al);
    try array.map(out.view(), col.view(), twice);
    for (0..2) |i| for (0..3) |j| try testing.expectEqual(@as(f64, @floatFromInt(2 * i)), out.view().at(&.{ i, j }));
    try array.zip(out.view(), constView(col.view()), row.view(), plus);
    for (0..2) |i| for (0..3) |j| try testing.expectEqual(@as(f64, @floatFromInt(i + j)), out.view().at(&.{ i, j }));
    // in place: out := out + row
    try array.zip(out.view(), out.view(), row.view(), plus);
    for (0..2) |i| for (0..3) |j| try testing.expectEqual(@as(f64, @floatFromInt(i + 2 * j)), out.view().at(&.{ i, j }));
    var wrong = try numbered(&.{ 3, 1 });
    defer wrong.deinit(al);
    try testing.expectError(error.DimensionMismatch, array.map(out.view(), wrong.view(), twice));
    var flat = try numbered(&.{2});
    defer flat.deinit(al);
    try testing.expectError(error.DimensionMismatch, array.zip(out.view(), col.view(), flat.view(), plus));
}

test "cat and repmat" {
    var a = try numbered(&.{ 2, 3 });
    defer a.deinit(al);
    var b = try numbered(&.{ 2, 1 });
    defer b.deinit(al);
    var c = try array.cat(f64, al, 1, &.{ constView(a.view()), constView(b.view()) });
    defer c.deinit(al);
    try testing.expectEqualSlices(usize, &.{ 2, 4 }, c.shape.dims[0..2]);
    try testing.expectEqualSlices(f64, &.{ 0, 1, 2, 3, 4, 5, 0, 1 }, c.data);
    var t = try numbered(&.{ 1, 3 });
    defer t.deinit(al);
    var d = try array.cat(f64, al, 0, &.{ constView(a.view()), constView(t.view()), constView(a.view()) });
    defer d.deinit(al);
    try testing.expectEqualSlices(usize, &.{ 5, 3 }, d.shape.dims[0..2]);
    for (0..3) |j| {
        try testing.expectEqual(a.view().at(&.{ 1, j }), d.view().at(&.{ 1, j }));
        try testing.expectEqual(t.view().at(&.{ 0, j }), d.view().at(&.{ 2, j }));
        try testing.expectEqual(a.view().at(&.{ 0, j }), d.view().at(&.{ 3, j }));
    }
    try testing.expectError(error.NoParts, array.cat(f64, al, 0, &.{}));
    try testing.expectError(error.DimensionOutOfRange, array.cat(f64, al, 2, &.{constView(a.view())}));
    try testing.expectError(error.DimensionMismatch, array.cat(f64, al, 0, &.{ constView(a.view()), constView(b.view()) }));
    var line = try numbered(&.{3});
    defer line.deinit(al);
    try testing.expectError(error.RankMismatch, array.cat(f64, al, 0, &.{ constView(a.view()), constView(line.view()) }));

    // `repmat(a, 2, 3)` of the reversed columns
    const rev = try a.view().slice(&.{ .all, .{ .range = .{ .start = 0, .end = 3, .step = -1 } } });
    var r = try array.repmat(al, rev, &.{ 2, 3 });
    defer r.deinit(al);
    try testing.expectEqualSlices(usize, &.{ 4, 9 }, r.shape.dims[0..2]);
    for (0..4) |i| for (0..9) |j| try testing.expectEqual(rev.at(&.{ i % 2, j % 3 }), r.view().at(&.{ i, j }));
    var none = try array.repmat(al, a.view(), &.{ 0, 2 });
    defer none.deinit(al);
    try testing.expectEqual(0, none.data.len);
    try testing.expectError(error.RankMismatch, array.repmat(al, a.view(), &.{2}));
}

/// `v`'s sum along `dim` at `index` (its `dim` entry ignored), in order.
fn sumAlong(v: anytype, index: [3]usize, dim: usize) f64 {
    var ix = index;
    var s: f64 = 0;
    for (0..v.shape.dims[dim]) |i| {
        ix[dim] = i;
        s += v.at(&ix);
    }
    return s;
}

test "sumDim, meanDim, prodDim: every dimension, sliced, reversed, broadcast" {
    var a = try numbered(&.{ 3, 4, 5 });
    defer a.deinit(al);
    const views = [_]array.ArrayView(f64){
        a.view(),
        try a.view().slice(&.{ .{ .range = .{ .start = 0, .end = 3, .step = -1 } }, .{ .range = .{ .start = 0, .end = 4, .step = 2 } }, .all }),
        try (try a.view().slice(&.{ .all, .{ .at = 1 }, .all })).broadcastTo(try .init(&.{ 3, 6, 5 })),
        try a.view().permute(&.{ 2, 0, 1 }),
    };
    for (views) |v| for (0..3) |dim| {
        var s = try array.sumDim(al, check.io, v, @intCast(dim));
        defer s.deinit(al);
        var m = try array.meanDim(al, check.io, v, @intCast(dim));
        defer m.deinit(al);
        try testing.expectEqual(1, s.shape.dims[dim]);
        const sv = s.view();
        var it = array.Iterator(1).init(s.shape, .{array.Layout.of(sv)});
        var index: [3]usize = .{ 0, 0, 0 };
        while (it.next()) |at| {
            const want = sumAlong(v, index, dim);
            try testing.expectEqual(want, s.data[at[0]]);
            try testing.expectEqual(want / @as(f64, @floatFromInt(v.shape.dims[dim])), m.data[at[0]]);
            // the next index of `s`'s shape, column-major
            for (0..3) |k| {
                index[k] += 1;
                if (index[k] < s.shape.dims[k]) break;
                index[k] = 0;
            }
        }
    };
    var p = try array.prodDim(al, check.io, (try a.view().slice(&.{ .{ .range = .{ .start = 1, .end = 3 } }, .{ .at = 0 }, .{ .at = 0 } })), 0);
    defer p.deinit(al);
    try testing.expectEqual(2, p.data[0]);
    try testing.expectError(error.DimensionOutOfRange, array.sumDim(al, check.io, a.view(), 3));
}

test "maxDim and minDim pass NaNs over; complex sumDim" {
    var a = try Array(f64).init(al, &.{ 3, 2 });
    defer a.deinit(al);
    const nan = std.math.nan(f64);
    @memcpy(a.data, &[_]f64{ 1, nan, -4, nan, nan, nan });
    var mx = try array.maxDim(al, check.io, a.view(), 0);
    defer mx.deinit(al);
    var mn = try array.minDim(al, check.io, a.view(), 0);
    defer mn.deinit(al);
    try testing.expectEqual(1, mx.data[0]);
    try testing.expectEqual(-4, mn.data[0]);
    try testing.expect(std.math.isNan(mx.data[1]) and std.math.isNan(mn.data[1]));

    var z = try Array(C64).init(al, &.{ 2, 3 });
    defer z.deinit(al);
    for (z.data, 0..) |*x, i| x.* = .init(@floatFromInt(i), -@as(f64, @floatFromInt(2 * i)));
    const zr = try z.view().slice(&.{ .all, .{ .range = .{ .start = 0, .end = 3, .step = -1 } } });
    var zs = try array.sumDim(al, check.io, zr, 1);
    defer zs.deinit(al);
    try testing.expectEqual(C64.init(6, -12), zs.data[0]);
    try testing.expectEqual(C64.init(9, -18), zs.data[1]);
}
