//! Tests of the 3 by 3 matrix helpers in `../matrix/__root__.zig`.

const std = @import("std");
const rstd = @import("rstd");
const vector = rstd.math.linalg.vector;
const matrix = rstd.math.linalg.matrix;

const V = vector.Vec(3, f64);
const M = matrix.StaticMat(3, 3, f64);

test "mat3: rows, columns, and elements" {
    const m = matrix.fromRows(M, .{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } });
    try std.testing.expectEqual(6.0, m.data[2][1]);
    try std.testing.expectEqual(@as(V, .{ 2, 5, 8 }), matrix.col(m, 1));
    try std.testing.expectEqual(@as(V, .{ 7, 8, 9 }), matrix.row(m, 2));
    try std.testing.expectEqual(@as(V, .{ 1, 5, 9 }), matrix.diagonal(m));
    try std.testing.expectEqual(@as(V, .{ 14, 32, 50 }), matrix.mxv(m, @as(V, .{ 1, 2, 3 })));
    const t = matrix.fromCols(M, .{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } });
    try std.testing.expectEqual(m.data, matrix.transpose(t).data);
}

test "mat3: the cross product matrix" {
    const w: V = .{ 0.3, -1.2, 2 };
    const v: V = .{ -0.5, 0.4, 1.1 };
    const got = matrix.mxv(matrix.crossmat(f64, w), v);
    const want = vector.cross(w, v);
    inline for (0..3) |i| try std.testing.expectApproxEqAbs(want[i], got[i], 1e-15);
}
