//! Tests: `gghrd_blocked.zig`'s `gghrdBlocked` and `gghrdAll`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const ops = @import("../ops.zig");
const blocked = @import("../gghrd_blocked.zig");

const testing = std.testing;
const Float = types.Float;
const scalar = ops.scalar;
const add = ops.add;
const sub = ops.sub;
const mul = ops.mul;
const conj = ops.conj;

/// `max |X Y Wᴴ - M| / max |M|`, every matrix `n x n`.
fn backError(comptime T: type, n: usize, x: []const T, y: []const T, w: []const T, m: []const T, tmp: []T) Float(T) {
    for (0..n) |j| for (0..n) |i| {
        var s = scalar(T, 0);
        for (0..n) |k| s = add(T, s, mul(T, x[i + k * n], y[k + j * n]));
        tmp[i + j * n] = s;
    };
    var worst: Float(T) = 0;
    var size: Float(T) = 0;
    for (0..n) |j| for (0..n) |i| {
        var s = scalar(T, 0);
        for (0..n) |k| s = add(T, s, mul(T, tmp[i + k * n], conj(T, w[j + k * n])));
        worst = @max(worst, ops.abs1(T, sub(T, s, m[i + j * n])));
        size = @max(size, ops.abs1(T, m[i + j * n]));
    };
    return worst / size;
}

/// `max |Xᴴ X - I|`.
fn unitary(comptime T: type, n: usize, x: []const T) Float(T) {
    var worst: Float(T) = 0;
    for (0..n) |i| for (0..n) |j| {
        var s = scalar(T, 0);
        for (0..n) |k| s = add(T, s, ops.mulConj(T, x[k + i * n], x[k + j * n]));
        worst = @max(worst, ops.abs1(T, sub(T, s, scalar(T, if (i == j) 1 else 0))));
    };
    return worst;
}

const Case = struct {
    fn run(comptime T: type, n: usize) !void {
        const al = testing.allocator;
        const nn = n * n;
        const buf = try al.alloc(T, 9 * nn);
        defer al.free(buf);
        const a0 = buf[0..nn];
        const b0 = buf[nn .. 2 * nn];
        const a = buf[2 * nn .. 3 * nn];
        const b = buf[3 * nn .. 4 * nn];
        const q = buf[4 * nn .. 5 * nn];
        const z = buf[5 * nn .. 6 * nn];
        const a2 = buf[6 * nn .. 7 * nn];
        const b2 = buf[7 * nn .. 8 * nn];
        const tmp = buf[8 * nn ..];
        check.fill(T, a0, n + 11);
        check.fill(T, b0, n + 12);
        for (0..n) |j| for (j + 1..n) |i| {
            b0[i + j * n] = scalar(T, 0);
        };
        @memcpy(a, a0);
        @memcpy(b, b0);
        try blocked.gghrdBlocked(al, check.io, T, .from_identity, .from_identity, n, a, n, b, n, q, n, z, n);
        for (0..n) |j| for (j + 1..n) |i| {
            try testing.expect(ops.isZero(T, b[i + j * n]));
            if (i > j + 1) try testing.expect(ops.isZero(T, a[i + j * n]));
        };
        const eps = std.math.floatEps(Float(T));
        const tol = 8 * @as(Float(T), @floatFromInt(n)) * eps;
        try testing.expect(unitary(T, n, q) <= tol);
        try testing.expect(unitary(T, n, z) <= tol);
        try testing.expect(backError(T, n, q, a, z, a0, tmp) <= tol);
        try testing.expect(backError(T, n, q, b, z, b0, tmp) <= tol);
        // without vectors, the same bits (the stored rotations cleared alone)
        @memcpy(a2, a0);
        @memcpy(b2, b0);
        var none: [1]T = undefined;
        try blocked.gghrdBlocked(al, check.io, T, .none, .none, n, a2, n, b2, n, &none, 1, &none, 1);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(a2));
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(b), std.mem.sliceAsBytes(b2));
        // accumulated into the identity, all of `Q` and `Z`'s rows: the same to rounding
        @memcpy(a2, a0);
        @memcpy(b2, b0);
        const q2 = tmp;
        const z2 = a0;
        for (0..n) |j| for (0..n) |i| {
            q2[i + j * n] = scalar(T, if (i == j) 1 else 0);
            z2[i + j * n] = q2[i + j * n];
        };
        try blocked.gghrdBlocked(al, check.io, T, .accumulate, .accumulate, n, a2, n, b2, n, q2, n, z2, n);
        for (q, q2, z, z2) |x, y, u, w| {
            try testing.expect(ops.abs1(T, sub(T, x, y)) <= tol);
            try testing.expect(ops.abs1(T, sub(T, u, w)) <= tol);
        }
    }
};

test "gghrdBlocked past the block size: Q H Zᴴ = A, Q T Zᴴ = B, H Hessenberg, T triangular, Q and Z unitary" {
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| {
        // one block of 31 or 32 columns, then 1 to 3 blocks of `2 nb` rows above the last
        for ([_]usize{ 33, 34, 35, 66, 97, 130 }) |n| try Case.run(T, n);
    }
}

test "gghrdAll is gghrd below blockedFrom, gghrdBlocked from it" {
    const al = testing.allocator;
    const gghrd = @import("../gghrd.zig").gghrd;
    inline for (.{ f32, types.Complex32 }) |T| {
        const from = blocked.blockedFrom(T);
        for ([_]usize{ from - 1, from }) |n| {
            const nn = n * n;
            const buf = try al.alloc(T, 8 * nn);
            defer al.free(buf);
            var s: [8][]T = undefined;
            for (&s, 0..) |*x, i| x.* = buf[i * nn ..][0..nn];
            check.fill(T, s[0], n);
            check.fill(T, s[1], n + 1);
            @memcpy(s[2], s[0]);
            @memcpy(s[3], s[1]);
            try blocked.gghrdAll(al, check.io, T, .from_identity, .from_identity, n, s[0], n, s[1], n, s[4], n, s[5], n);
            if (n < from) {
                try gghrd(T, .from_identity, .from_identity, n, 0, n, s[2], n, s[3], n, s[6], n, s[7], n);
            } else try blocked.gghrdBlocked(al, check.io, T, .from_identity, .from_identity, n, s[2], n, s[3], n, s[6], n, s[7], n);
            for ([_][2]usize{ .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 } }) |p| try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(s[p[0]]), std.mem.sliceAsBytes(s[p[1]]));
        }
    }
}
