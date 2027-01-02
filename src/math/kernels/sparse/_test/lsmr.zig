//! `lsmr` (#1132): overdetermined real and complex least squares, a
//! consistent square system, `damp`, a zero `b`, f32 and the iteration limit,
//! checked by the (damped) normal equations.

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../blas/_test/check.zig");
const ops = @import("../../lapack/ops.zig");
const types = rstd.math.kernels.blas.types;
const sparse = rstd.math.kernels.sparse;
const operators = @import("operators.zig");

const testing = std.testing;
const Float = types.Float;
const Rect = operators.Rect;
const norm = operators.norm;

/// `‖Aᴴ (b - A x) - damp² x‖ / (‖A‖² ‖x‖ + ‖A‖ ‖b‖)`, `‖A‖` Frobenius: zero
/// at the (damped) least-squares solution.
fn normalResidual(comptime T: type, d: *const Rect(T), damp: Float(T), b: []const T, x: []const T) !Float(T) {
    const al = testing.allocator;
    const r = try al.alloc(T, d.m);
    defer al.free(r);
    const g = try al.alloc(T, d.n);
    defer al.free(g);
    try Rect(T).apply(d, check.io, x, r);
    for (r, b) |*ri, bi| ri.* = ops.sub(T, bi, ri.*);
    try Rect(T).applyH(d, check.io, r, g);
    for (g, x) |*gi, xi| gi.* = ops.sub(T, gi.*, ops.mulReal(T, xi, damp * damp));
    const na = norm(T, d.a);
    return norm(T, g) / (na * na * norm(T, x) + na * norm(T, b));
}

/// A random `m x n` matrix and `m` right-hand side.
fn problem(comptime T: type, m: usize, n: usize, seed: u64) !struct { a: []T, b: []T } {
    const al = testing.allocator;
    const a = try al.alloc(T, m * n);
    errdefer al.free(a);
    check.fill(T, a, seed);
    const b = try al.alloc(T, m);
    check.fill(T, b, seed + 1);
    return .{ .a = a, .b = b };
}

fn solve(comptime T: type, d: *const Rect(T), damp: Float(T), tol: Float(T), max: usize, b: []const T, x: []T) sparse.SolveError!sparse.SolveReport {
    return sparse.lsmr(testing.allocator, check.io, T, d.op(), d.opH(), damp, tol, tol, max, b, x);
}

test "lsmr: overdetermined least squares, real, complex and f32" {
    const al = testing.allocator;
    inline for (.{ f64, std.math.Complex(f64), f32 }) |T| {
        const tol: Float(T) = if (Float(T) == f32) 1e-6 else 1e-12;
        const bound: Float(T) = if (Float(T) == f32) 1e-4 else 1e-10;
        const p = try problem(T, 40, 12, 1132);
        defer al.free(p.a);
        defer al.free(p.b);
        const d: Rect(T) = .{ .m = 40, .n = 12, .a = p.a };
        const x = try al.alloc(T, 12);
        defer al.free(x);
        @memset(x, ops.zero(T));
        const rep = try solve(T, &d, 0, tol, 200, p.b, x);
        try testing.expect(rep.iterations > 0 and rep.iterations <= 200);
        try testing.expect(try normalResidual(T, &d, 0, p.b, x) <= bound);
        // inconsistent: the residual stays
        try testing.expect(rep.residual > 0.1);
    }
}

test "lsmr: a consistent square system, and damp" {
    const al = testing.allocator;
    const n = 15;
    const p = try problem(f64, n, n, 7);
    defer al.free(p.a);
    defer al.free(p.b);
    for (0..n) |i| p.a[i * n + i] += 8;
    const d: Rect(f64) = .{ .m = n, .n = n, .a = p.a };
    var x: [n]f64 = @splat(0);
    const rep = try solve(f64, &d, 0, 1e-12, 100, p.b, &x);
    try testing.expect(rep.residual <= 1e-10);
    var r: [n]f64 = undefined;
    try Rect(f64).apply(&d, check.io, &x, &r);
    for (&r, p.b) |*ri, bi| ri.* = bi - ri.*;
    try testing.expect(norm(f64, &r) <= 1e-10 * norm(f64, p.b));
    // damped: the normal equations `(AᴴA + damp² I) x = Aᴴ b`
    var xd: [n]f64 = @splat(0);
    _ = try solve(f64, &d, 0.5, 1e-12, 100, p.b, &xd);
    try testing.expect(try normalResidual(f64, &d, 0.5, p.b, &xd) <= 1e-10);
    try testing.expect(norm(f64, &xd) < norm(f64, &x));
}

test "lsmr: a zero b, a first guess, the iteration limit" {
    const al = testing.allocator;
    const p = try problem(f64, 40, 12, 99);
    defer al.free(p.a);
    defer al.free(p.b);
    const d: Rect(f64) = .{ .m = 40, .n = 12, .a = p.a };
    const zero: [40]f64 = @splat(0);
    var x: [12]f64 = @splat(1);
    const rep = try solve(f64, &d, 0, 1e-12, 100, &zero, &x);
    try testing.expectEqual(@as(usize, 0), rep.iterations);
    for (x) |xi| try testing.expectEqual(@as(f64, 0), xi);
    // from the solution: met at once
    @memset(&x, 0);
    _ = try solve(f64, &d, 0, 1e-12, 200, p.b, &x);
    const again = try solve(f64, &d, 0, 1e-8, 200, p.b, &x);
    try testing.expect(again.iterations <= 1);
    @memset(&x, 0);
    try testing.expectError(error.NoConvergence, solve(f64, &d, 0, 1e-14, 2, p.b, &x));
    try testing.expectError(error.NoConvergence, solve(f64, &d, 0, 1e-14, 0, p.b, &x));
}
