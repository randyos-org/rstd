//! `JacobiPreconditioner` (#1134): the operator against `x / diag` for
//! every type, CG with it on a badly scaled system, and the errors.

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../blas/_test/check.zig");
const ops = @import("../../lapack/ops.zig");
const types = rstd.math.kernels.blas.types;
const sparse = rstd.math.kernels.sparse;
const operators = @import("operators.zig");
const util = @import("util.zig");

const testing = std.testing;
const Dense = operators.Dense;
const tridiag = operators.tridiag;
const value = operators.value;

test "jacobi: the operator is x / diag" {
    const al = testing.allocator;
    inline for (util.all_types) |T| {
        const n = 9;
        var a = try util.random(T, al, n, n, 300, 41);
        defer a.deinit(al);
        // a nonzero diagonal on top of the random entries
        for (0..n) |i| a.d.data[i * n + i] = ops.add(T, a.d.data[i * n + i], value(T, 3 + @as(f64, @floatFromInt(i)), 1));
        var s = try sparse.CompressedColumns(T).fromDense(al, a.d.data, n, n, n, -1);
        defer s.deinit(al);
        var p = try sparse.JacobiPreconditioner(T).init(al, s);
        defer p.deinit(al);
        var x: [n]T = undefined;
        check.fill(T, &x, 5);
        var y: [n]T = undefined;
        const op = p.operator();
        try op.apply(op.ctx, check.io, &x, &y);
        var want: [n]T = undefined;
        for (&want, x, 0..) |*w, xi, i| w.* = ops.div(T, xi, a.d.data[i * n + i]);
        try check.expectCloseSlices(T, &want, &y, util.tol(T, 2, 1));
    }
}

test "jacobi: CG on a badly scaled Laplacian takes fewer iterations" {
    const al = testing.allocator;
    const n = 60;
    var a: [n * n]f64 = undefined;
    var diag: [n]f64 = undefined;
    tridiag(f64, &a, &diag, n, -1, 2.5, -1);
    // `S T S`, `S` from 1 to 1000 down the diagonal: still SPD
    for (0..n) |i| {
        const sc = std.math.pow(f64, 1000, @as(f64, @floatFromInt(i)) / (n - 1));
        for (0..n) |j| {
            a[j * n + i] *= sc;
            a[i * n + j] *= sc;
        }
    }
    var s = try sparse.CompressedColumns(f64).fromDense(al, &a, n, n, n, 0);
    defer s.deinit(al);
    var p = try sparse.JacobiPreconditioner(f64).init(al, s);
    defer p.deinit(al);
    const d: Dense(f64) = .{ .n = n, .a = &a };
    var b: [n]f64 = undefined;
    for (&b, 0..) |*bi, i| bi.* = @sin(@as(f64, @floatFromInt(i)));
    var x: [n]f64 = @splat(0);
    const plain = try sparse.cg(al, check.io, f64, d.op(), null, 1e-10, 2000, &b, &x);
    @memset(&x, 0);
    const pre = try sparse.cg(al, check.io, f64, d.op(), p.operator(), 1e-10, 2000, &b, &x);
    try testing.expect(try d.residual(&b, &x) <= 1e-9 * operators.norm(f64, &b));
    try testing.expect(pre.iterations < plain.iterations);
}

test "jacobi: a non-square matrix, a missing or zero diagonal" {
    const al = testing.allocator;
    var t = try sparse.Triplets(f64).init(3, 3);
    defer t.deinit(al);
    try t.append(al, 0, 0, 1);
    try t.append(al, 2, 2, 1);
    try t.append(al, 0, 1, 1);
    var missing = try t.toCompressedColumns(al);
    defer missing.deinit(al);
    try testing.expectError(error.Singular, sparse.JacobiPreconditioner(f64).init(al, missing));
    try t.append(al, 1, 1, 0);
    var zero = try t.toCompressedColumns(al);
    defer zero.deinit(al);
    try testing.expectError(error.Singular, sparse.JacobiPreconditioner(f64).init(al, zero));
    var r = try util.random(f64, al, 3, 4, 500, 2);
    defer r.deinit(al);
    try testing.expectError(error.DimensionMismatch, sparse.JacobiPreconditioner(f64).init(al, r.s));
}
