//! `../real_multishift.zig`'s multishift QR against `lahqr`: the Schur
//! form, `Z T Zᵀ = H`, and the eigenvalues; `gees` through it.

const std = @import("std");
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const real_schur = @import("../real_schur.zig");
const real_multishift = @import("../real_multishift.zig");
const schur = @import("../schur.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;

fn product(comptime F: type, out: Mat(F), x: Mat(F), y: Mat(F), yt: bool) void {
    const n = out.rows;
    for (0..n) |j| for (0..n) |i| {
        var s: F = 0;
        for (0..n) |p| s += x.get(i, p) * (if (yt) y.get(j, p) else y.get(p, j));
        out.at(i, j).* = s;
    };
}

/// Each of `(re, im)` matched to the nearest unmatched of `(lr, li)`,
/// within `tol`.
fn expectMatched(comptime F: type, re: []const F, im: []const F, lr: []const F, li: []const F, used: []bool, tol: F) !void {
    @memset(used, false);
    for (re, im) |a, b| {
        var best: ?usize = null;
        var dist = std.math.inf(F);
        for (lr, li, 0..) |c, d, k| {
            const e = @abs(a - c) + @abs(b - d);
            if (!used[k] and e < dist) {
                dist = e;
                best = k;
            }
        }
        try testing.expect(dist <= tol);
        used[best.?] = true;
    }
}

fn multishiftCase(comptime F: type, n: usize, kind: usize) !void {
    const al = testing.allocator;
    const h0 = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, h0);
    check.fill(F, h0.ptr[0 .. n * n], n + 31 * kind);
    // graded: rows and columns scaled by powers of 2
    if (kind == 1) for (0..n) |j| for (0..n) |i| {
        h0.at(i, j).* *= std.math.ldexp(@as(F, 1), @as(i32, @intCast(i % 7)) - @as(i32, @intCast(j % 5)));
    };
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        h0.at(i, j).* = 0;
    };
    const t = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, t);
    t.copyFrom(h0);
    const z = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, z);
    z.identity();
    const buf = try al.alloc(F, 4 * n);
    defer al.free(buf);
    const wr = buf[0..n];
    const wi = buf[n .. 2 * n];
    try testing.expectEqual(@as(usize, 0), try real_multishift.multishift(al, check.io, F, true, t, z, wr, wi, 0, n));
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        t.at(i, j).* = 0;
    };
    // quasi-triangular: no two subdiagonal entries in a row
    for (1..n - 1) |k| try testing.expect(t.get(k, k - 1) == 0 or t.get(k + 1, k) == 0);
    const t1 = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, t1);
    const t2 = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, t2);
    product(F, t1, z, t, false);
    product(F, t2, t1, z, true);
    const norm = @max(auxiliary.normMax(F, h0), 1);
    const tol = 128 * std.math.floatEps(F) * @sqrt(8 * @as(F, @floatFromInt(n))) * norm;
    for (0..n) |j| for (0..n) |i| {
        try testing.expect(@abs(t2.get(i, j) - h0.get(i, j)) <= tol);
    };
    // the eigenvalues as `lahqr`'s
    const l = try ops.alloc(F, al, n, n);
    defer ops.free(F, al, l);
    l.copyFrom(h0);
    const lr = buf[2 * n .. 3 * n];
    const li = buf[3 * n ..];
    try testing.expectEqual(@as(usize, 0), real_schur.lahqr(check.io, F, false, l, null, lr, li, 0, n));
    const used = try al.alloc(bool, n);
    defer al.free(used);
    try expectMatched(F, wr, wi, lr, li, used, @sqrt(std.math.floatEps(F)) * norm * 64);
}

test "real multishift QR: the Schur form and lahqr's eigenvalues, n = 75 to 200" {
    inline for (.{ f64, f32 }) |F| {
        for ([_]usize{ 75, 100, 150, 200 }) |n| for (0..2) |kind| try multishiftCase(F, n, kind);
    }
}

test "gees takes the multishift QR from route_from: A = Z T Zᵀ, T quasi-triangular" {
    const al = testing.allocator;
    inline for (.{ f64, f32 }) |F| {
        const n = real_multishift.route_from + 10;
        const a0 = try ops.alloc(F, al, n, n);
        defer ops.free(F, al, a0);
        check.fill(F, a0.ptr[0 .. n * n], 7);
        const t = try ops.alloc(F, al, n, n);
        defer ops.free(F, al, t);
        t.copyFrom(a0);
        const z = try ops.alloc(F, al, n, n);
        defer ops.free(F, al, z);
        const w = try al.alloc(F, 2 * n);
        defer al.free(w);
        try testing.expectEqual(@as(usize, 0), try schur.gees(al, check.io, F, .compute, null, n, t.slice(), n, .{ .re = w[0..n], .im = w[n..] }, z.slice(), n, null));
        for (0..n) |j| for (@min(j + 2, n)..n) |i| try testing.expectEqual(@as(F, 0), t.get(i, j));
        for (1..n - 1) |k| try testing.expect(t.get(k, k - 1) == 0 or t.get(k + 1, k) == 0);
        const t1 = try ops.alloc(F, al, n, n);
        defer ops.free(F, al, t1);
        const t2 = try ops.alloc(F, al, n, n);
        defer ops.free(F, al, t2);
        product(F, t1, z, t, false);
        product(F, t2, t1, z, true);
        const tol = 256 * std.math.floatEps(F) * @as(F, @floatFromInt(n + 1)) * @max(auxiliary.normMax(F, a0), 1);
        for (0..n) |j| for (0..n) |i| try testing.expect(@abs(t2.get(i, j) - a0.get(i, j)) <= tol);
    }
}
