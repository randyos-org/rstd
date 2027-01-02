//! `add` (#1128) against dense sums: the values, the union pattern, stored
//! zeros where entries cancel, shapes.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../../lapack/ops.zig");
const check = @import("../../blas/_test/check.zig");
const util = @import("util.zig");

const testing = std.testing;

/// Whether `a` stores position (`i`, `j`).
fn stores(a: anytype, i: usize, j: usize) bool {
    for (a.row[a.col_start[j]..a.col_start[j + 1]]) |r| if (r == i) return true;
    return false;
}

test "add against dense sums, the union pattern" {
    const al = testing.allocator;
    inline for (util.all_types) |T| {
        for ([_][2]usize{ .{ 1, 1 }, .{ 9, 6 }, .{ 20, 30 }, .{ 0, 5 }, .{ 4, 0 } }, 0..) |s, k| {
            var a = try util.random(T, al, s[0], s[1], 250, k + 80);
            defer a.deinit(al);
            var b = try util.random(T, al, s[0], s[1], 300, k + 90);
            defer b.deinit(al);
            const alpha = check.val(T, 1.5, -0.5);
            const beta = check.val(T, -0.75, 2);
            var c = try a.s.add(al, alpha, b.s, beta);
            defer c.deinit(al);
            try testing.expect(util.valid(T, c));
            try testing.expectEqual(a.s.rows, c.rows);
            try testing.expectEqual(a.s.cols, c.cols);
            var union_count: usize = 0;
            for (0..s[1]) |j| for (0..s[0]) |i| {
                const in = stores(a.s, i, j) or stores(b.s, i, j);
                union_count += @intFromBool(in);
                try testing.expectEqual(in, stores(c, i, j));
            };
            try testing.expectEqual(union_count, c.nonzeros());
            const got = try util.dense(T, al, c);
            defer got.deinit(al);
            const want = try al.alloc(T, s[0] * s[1]);
            defer al.free(want);
            for (want, a.d.data, b.d.data) |*w, x, y| w.* = ops.add(T, ops.mul(T, alpha, x), ops.mul(T, beta, y));
            try check.expectCloseSlices(T, want, got.data, util.tol(T, 2, 1));
        }
    }
}

test "add: entries that cancel stay as stored zeros" {
    const al = testing.allocator;
    inline for (.{ f64, types.Complex32 }) |T| {
        var a = try util.random(T, al, 12, 9, 300, 5);
        defer a.deinit(al);
        var c = try a.s.add(al, ops.one(T), a.s, ops.neg(T, ops.one(T)));
        defer c.deinit(al);
        try testing.expectEqualSlices(u32, a.s.col_start, c.col_start);
        try testing.expectEqualSlices(u32, a.s.row, c.row);
        for (c.value) |v| try testing.expect(ops.isZero(T, v));
    }
}

test "add: shapes must match" {
    const al = testing.allocator;
    var a = try util.random(f64, al, 6, 5, 400, 6);
    defer a.deinit(al);
    var b = try util.random(f64, al, 5, 6, 400, 7);
    defer b.deinit(al);
    var c = try util.random(f64, al, 6, 4, 400, 8);
    defer c.deinit(al);
    try testing.expectError(error.DimensionMismatch, a.s.add(al, 1, b.s, 1));
    try testing.expectError(error.DimensionMismatch, a.s.add(al, 1, c.s, 1));
}
