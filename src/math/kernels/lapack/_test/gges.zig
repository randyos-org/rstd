//! Tests: `gges.zig`'s `gges`, the ordered form.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const schur = @import("../schur.zig");
const gges_mod = @import("../gges.zig");
const pencil = @import("pencil.zig");

const testing = std.testing;
const Float = types.Float;
const isComplex = types.isComplex;
const Eigenvalues = schur.Eigenvalues;
const PairSelector = gges_mod.PairSelector;

/// Picks the eigenvalues inside the unit circle, `|alpha| < |beta|`.
fn Inside(comptime T: type) type {
    return struct {
        fn real(ar: Float(T), ai: Float(T), b: Float(T)) bool {
            return std.math.hypot(ar, ai) < @abs(b);
        }
        fn complex(a: T, b: T) bool {
            return ops.abs(T, a) < ops.abs(T, b);
        }
        fn all(a: T, b: T) bool {
            _ = .{ a, b };
            return true;
        }
        fn allReal(ar: Float(T), ai: Float(T), b: Float(T)) bool {
            _ = .{ ar, ai, b };
            return true;
        }
        const pick: PairSelector(T) = if (isComplex(T)) &complex else &real;
        const every: PairSelector(T) = if (isComplex(T)) &all else &allReal;
    };
}

fn inside(comptime T: type, w: Eigenvalues(T), beta: []const T, i: usize) bool {
    return if (comptime isComplex(T)) Inside(T).complex(w[i], beta[i]) else Inside(T).real(w.re[i], w.im[i], beta[i]);
}

fn ggesCase(comptime T: type, n: usize, seed: u64) !void {
    const al = testing.allocator;
    const F = Float(T);
    const complex = comptime isComplex(T);
    const nn = n * n;
    const buf = try al.alloc(T, 6 * nn + 3 * n);
    defer al.free(buf);
    const a0 = buf[0..nn];
    const b0 = buf[nn .. 2 * nn];
    const a = buf[2 * nn .. 3 * nn];
    const b = buf[3 * nn .. 4 * nn];
    const q = buf[4 * nn .. 5 * nn];
    const z = buf[5 * nn .. 6 * nn];
    const e = buf[6 * nn ..];
    const w: Eigenvalues(T) = if (complex) e[0..n] else .{ .re = e[0..n], .im = e[n .. 2 * n] };
    const beta = e[2 * n ..];
    check.fill(T, a0, seed);
    check.fill(T, b0, seed + 1);
    const ld = @max(n, 1);
    // without `select`, `ggesComplex`'s or `ggesReal`'s bits and 0
    @memcpy(a, a0);
    @memcpy(b, b0);
    try testing.expectEqual(0, try gges_mod.gges(al, check.io, T, .compute, .compute, null, n, a, ld, b, ld, w, beta, q, ld, z, ld));
    const plain = try al.alloc(T, 2 * nn);
    defer al.free(plain);
    @memcpy(plain[0..nn], a0);
    @memcpy(plain[nn..], b0);
    const pw = try al.alloc(T, 3 * n);
    defer al.free(pw);
    const pq = try al.alloc(T, 2 * nn);
    defer al.free(pq);
    if (complex) {
        try gges_mod.ggesComplex(al, check.io, T, .compute, .compute, n, plain[0..nn], ld, plain[nn..], ld, pw[0..n], pw[2 * n ..], pq[0..nn], ld, pq[nn..], ld);
    } else try gges_mod.ggesReal(al, check.io, T, .compute, .compute, n, plain[0..nn], ld, plain[nn..], ld, pw[0..n], pw[n .. 2 * n], pw[2 * n ..], pq[0..nn], ld, pq[nn..], ld);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(plain[0..nn]), std.mem.sliceAsBytes(a));
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(pq[0..nn]), std.mem.sliceAsBytes(q));
    // how many the unordered form has inside, a pair counted whole
    var want: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const pair = !complex and (if (comptime complex) false else w.im[i] != 0);
        const p = inside(T, w, beta, i) or (pair and inside(T, w, beta, i + 1));
        if (p) want += if (pair) 2 else 1;
        if (pair) i += 1;
    }
    // with `select`: the picked first, the forms and factors as before
    @memcpy(a, a0);
    @memcpy(b, b0);
    const sdim = try gges_mod.gges(al, check.io, T, .compute, .compute, Inside(T).pick, n, a, ld, b, ld, w, beta, q, ld, z, ld);
    try testing.expectEqual(want, sdim);
    i = 0;
    while (i < n) : (i += 1) {
        const pair = !complex and (if (comptime complex) false else w.im[i] != 0);
        const p = inside(T, w, beta, i) or (pair and inside(T, w, beta, i + 1));
        try testing.expectEqual(i < sdim, p);
        if (pair) i += 1;
    }
    const tol = 60 * @as(F, @floatFromInt(nn)) * std.math.floatEps(F);
    for (0..n) |j| for (j + 1..n) |r| {
        try testing.expect(ops.isZero(T, b[r + j * n]));
        const pair_row = !complex and r == j + 1 and (if (comptime complex) false else w.im[j] != 0);
        if (!pair_row) try testing.expect(ops.isZero(T, a[r + j * n]));
    };
    try testing.expect(pencil.unitary(T, n, q) <= tol);
    try testing.expect(pencil.unitary(T, n, z) <= tol);
    try testing.expect(pencil.residual(T, n, q, a, z, a0) <= tol * 4);
    try testing.expect(pencil.residual(T, n, q, b, z, b0) <= tol * 4);
    // everything picked: all of them
    @memcpy(a, a0);
    @memcpy(b, b0);
    try testing.expectEqual(n, try gges_mod.gges(al, check.io, T, .none, .none, Inside(T).every, n, a, ld, b, ld, w, beta, q, ld, z, ld));
}

test "gges: select's eigenvalues first, sdim their count, (A, B) = (Q S Zᴴ, Q T Zᴴ)" {
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| for ([_]usize{ 0, 1, 2, 5, 13, 30 }) |n| try ggesCase(T, n, n * 5 + 3);
}

test "gges: short slices" {
    const T = f64;
    var a: [4]T = .{ 1, 2, 3, 4 };
    var b: [4]T = .{ 1, 0, 0, 1 };
    var re: [2]T = undefined;
    var im: [1]T = undefined;
    var beta: [2]T = undefined;
    var none: [1]T = undefined;
    try testing.expectError(error.SliceTooShort, gges_mod.gges(testing.allocator, check.io, T, .none, .none, null, 2, &a, 2, &b, 2, .{ .re = &re, .im = &im }, &beta, &none, 1, &none, 1));
}
