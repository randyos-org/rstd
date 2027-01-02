//! `IncompleteLu` (#1135): `L U` against `A` on its pattern, an exact factor
//! where there is no fill, GMRES and BiCGSTAB with it on a 2D
//! convection-diffusion matrix, and the errors.

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../blas/_test/check.zig");
const ops = @import("../../lapack/ops.zig");
const sparse = rstd.math.kernels.sparse;
const operators = @import("operators.zig");
const util = @import("util.zig");

const testing = std.testing;
const Dense = operators.Dense;
const value = operators.value;

/// The 5-point convection-diffusion matrix on a `g x g` grid, `n = g²`,
/// column-major: `4 + c` on the diagonal, `-1 ± c/2` to the neighbors.
fn convection(comptime T: type, a: []T, g: usize, c: f64) void {
    const n = g * g;
    @memset(a, ops.zero(T));
    for (0..g) |y| for (0..g) |x| {
        const i = y * g + x;
        a[i * n + i] = value(T, 4, 0);
        if (x > 0) a[(i - 1) * n + i] = value(T, -1 - c / 2, 0);
        if (x + 1 < g) a[(i + 1) * n + i] = value(T, -1 + c / 2, 0);
        if (y > 0) a[(i - g) * n + i] = value(T, -1 - c / 4, 0);
        if (y + 1 < g) a[(i + g) * n + i] = value(T, -1 + c / 4, 0);
    };
}

test "ilu: L U is A on A's pattern, every type" {
    const al = testing.allocator;
    inline for (util.all_types) |T| {
        const n = 12;
        var a = try util.random(T, al, n, n, 250, 1135);
        defer a.deinit(al);
        for (0..n) |i| a.d.data[i * n + i] = ops.add(T, a.d.data[i * n + i], value(T, 6, 1));
        var s = try sparse.CompressedColumns(T).fromDense(al, a.d.data, n, n, n, 0);
        defer s.deinit(al);
        var f = try sparse.IncompleteLu(T).init(al, s);
        defer f.deinit(al);
        // dense `L` (unit) and `U` from the factor
        var l: [n * n]T = @splat(ops.zero(T));
        var u: [n * n]T = @splat(ops.zero(T));
        for (0..n) |i| {
            l[i * n + i] = ops.one(T);
            for (f.lu.row_start[i]..f.lu.row_start[i + 1]) |p| {
                const j = f.lu.col[p];
                if (j < i) l[j * n + i] = f.lu.value[p] else u[j * n + i] = f.lu.value[p];
            }
        }
        for (0..n) |j| for (s.col_start[j]..s.col_start[j + 1]) |p| {
            const i = s.row[p];
            var t = ops.zero(T);
            for (0..n) |k| t = ops.add(T, t, ops.mul(T, l[k * n + i], u[j * n + k]));
            try check.expectCloseSlices(T, &.{s.value[p]}, &.{t}, util.tol(T, n, 16));
        };
    }
}

test "ilu: without fill it is the exact LU" {
    const al = testing.allocator;
    const n = 20;
    var a: [n * n]f64 = undefined;
    var diag: [n]f64 = undefined;
    operators.tridiag(f64, &a, &diag, n, -1.5, 4, -0.5);
    var s = try sparse.CompressedColumns(f64).fromDense(al, &a, n, n, n, 0);
    defer s.deinit(al);
    var f = try sparse.IncompleteLu(f64).init(al, s);
    defer f.deinit(al);
    const d: Dense(f64) = .{ .n = n, .a = &a };
    var x: [n]f64 = undefined;
    check.fill(f64, &x, 3);
    var ax: [n]f64 = undefined;
    try Dense(f64).apply(&d, check.io, &x, &ax);
    var back: [n]f64 = undefined;
    const op = f.operator();
    try op.apply(op.ctx, check.io, &ax, &back);
    try check.expectCloseSlices(f64, &x, &back, util.tol(f64, n, 16));
}

test "ilu: GMRES and BiCGSTAB on convection-diffusion take fewer iterations" {
    const al = testing.allocator;
    const g = 10;
    const n = g * g;
    var a: [n * n]f64 = undefined;
    convection(f64, &a, g, 1.2);
    var s = try sparse.CompressedColumns(f64).fromDense(al, &a, n, n, n, 0);
    defer s.deinit(al);
    var f = try sparse.IncompleteLu(f64).init(al, s);
    defer f.deinit(al);
    const d: Dense(f64) = .{ .n = n, .a = &a };
    var b: [n]f64 = undefined;
    for (&b, 0..) |*bi, i| bi.* = @cos(@as(f64, @floatFromInt(i)));
    inline for (.{ operators.Solver{ .gmres = 30 }, operators.Solver.bicgstab }) |solver| {
        var x: [n]f64 = @splat(0);
        const plain = try operators.expectSolves(f64, solver, &d, null, 1e-10, &b, &x);
        @memset(&x, 0);
        const pre = try operators.expectSolves(f64, solver, &d, f.operator(), 1e-10, &b, &x);
        try testing.expect(pre.iterations < plain.iterations);
    }
}

test "ilu: a non-square matrix, a missing diagonal, a zero pivot" {
    const al = testing.allocator;
    var t = try sparse.Triplets(f64).init(2, 2);
    defer t.deinit(al);
    try t.append(al, 0, 1, 1);
    try t.append(al, 1, 0, 1);
    try t.append(al, 1, 1, 1);
    var missing = try t.toCompressedColumns(al);
    defer missing.deinit(al);
    try testing.expectError(error.Singular, sparse.IncompleteLu(f64).init(al, missing));
    // `[1 1; 1 1]`: the second pivot is 0
    try t.append(al, 0, 0, 1);
    var zero = try t.toCompressedColumns(al);
    defer zero.deinit(al);
    try testing.expectError(error.Singular, sparse.IncompleteLu(f64).init(al, zero));
    var r = try util.random(f64, al, 3, 4, 500, 2);
    defer r.deinit(al);
    try testing.expectError(error.DimensionMismatch, sparse.IncompleteLu(f64).init(al, r.s));
}
