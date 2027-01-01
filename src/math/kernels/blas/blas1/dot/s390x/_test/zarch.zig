//! Tests of zarch's `dot` ports (`../zarch.zig`) against scalar models of
//! upstream's `kernel/zarch/{d,c,z}dot.c`, bit for bit, on any machine,
//! under both contraction policies: whole blocks and the rest, unit and
//! strided, special values among the elements.

const std = @import("std");
const fma = @import("../../../../fma.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const util = @import("../../../../util.zig");
const zarch = @import("../zarch.zig");

const Slot = util.Slot;

/// `ddot.c`: 16-element blocks, two-lane vector `q` into sum `q`.
fn ddotModel(comptime fuse: bool, n: usize, x: []const f64, incx: usize, y: []const f64, incy: usize) f64 {
    if (incx == 1 and incy == 1) {
        const n1 = n - n % 16;
        var dot: f64 = 0;
        if (n1 > 0) {
            var a: [8][2]f64 = @splat(@splat(0));
            for (0..n1 / 2) |v| for (0..2) |l| {
                a[v % 8][l] = @mulAdd(f64, x[2 * v + l], y[2 * v + l], a[v % 8][l]);
            };
            var s = a[0];
            for (1..8) |q| for (0..2) |l| {
                s[l] += a[q][l];
            };
            dot = s[0] + s[1];
        }
        for (n1..n) |i| dot = fma.madd(fuse, f64, y[i], x[i], dot);
        return dot;
    }
    var t1: f64 = 0;
    var t2: f64 = 0;
    var i: usize = 0;
    while (i + 4 <= n) : (i += 4) {
        t1 += fma.madd(fuse, f64, y[i * incy], x[i * incx], y[(i + 2) * incy] * x[(i + 2) * incx]);
        t2 += fma.madd(fuse, f64, y[(i + 1) * incy], x[(i + 1) * incx], y[(i + 3) * incy] * x[(i + 3) * incx]);
    }
    while (i < n) : (i += 1) t1 = fma.madd(fuse, f64, y[i * incy], x[i * incx], t1);
    return t1 + t2;
}

/// `cdot.c` and `zdot.c`: blocks of eight vectors, vector `q` into sum
/// `q % 4` of `x*y` and of `swapped(x)*y`; `cdot` adds lanes 0 and 2, 1 and 3.
fn cdotModel(comptime F: type, comptime conj: bool, comptime fuse: bool, n: usize, x: []const F, incx: usize, y: []const F, incy: usize) [2]F {
    const W = 16 / @sizeOf(F);
    var dot: [4]F = @splat(0);
    if (incx == 1 and incy == 1) {
        const mask: usize = if (F == f32) 16 else 8;
        const n1 = n - n % mask;
        if (n1 > 0) {
            var d: [4][4]F = @splat(@splat(0));
            var dd: [4][4]F = @splat(@splat(0));
            for (0..2 * n1 / W) |v| for (0..W) |l| {
                const e = W * v + l;
                const sw = if (l % 2 == 0) e + 1 else e - 1;
                d[v % 4][l] = @mulAdd(F, x[e], y[e], d[v % 4][l]);
                dd[v % 4][l] = @mulAdd(F, x[sw], y[e], dd[v % 4][l]);
            };
            var s: [4]F = undefined;
            var t: [4]F = undefined;
            for (0..W) |l| {
                s[l] = ((d[0][l] + d[1][l]) + d[2][l]) + d[3][l];
                t[l] = ((dd[0][l] + dd[1][l]) + dd[2][l]) + dd[3][l];
            }
            dot = if (W == 2) .{ s[0], s[1], t[1], t[0] } else .{ s[0] + s[2], s[1] + s[3], t[1] + t[3], t[0] + t[2] };
        }
        for (n1..n) |i| step(F, fuse, &dot, x[2 * i ..], y[2 * i ..]);
    } else for (0..n) |i| step(F, fuse, &dot, x[2 * i * incx ..], y[2 * i * incy ..]);
    return if (conj) .{ dot[0] + dot[1], dot[2] - dot[3] } else .{ dot[0] - dot[1], dot[2] + dot[3] };
}

fn step(comptime F: type, comptime fuse: bool, dot: *[4]F, x: []const F, y: []const F) void {
    dot[0] = fma.madd(fuse, F, x[0], y[0], dot[0]);
    dot[1] = fma.madd(fuse, F, x[1], y[1], dot[1]);
    dot[2] = fma.madd(fuse, F, x[0], y[1], dot[2]);
    dot[3] = fma.madd(fuse, F, x[1], y[0], dot[3]);
}

const sizes = [_]usize{ 0, 1, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 47, 48, 63, 64, 65, 100, 129 };

test "zarch's dot ports sum in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    var x: [2 * 3 * 140]f64 = undefined;
    var y: [2 * 3 * 140]f64 = undefined;
    inline for (.{ false, true }) |fuse| {
        const k = zarch.With(fuse).entry(.ddot_k);
        for (sizes) |n| for ([_]usize{ 1, 2, 3 }) |inc| {
            check.fillMixed(f64, &x, 3 * n + inc);
            check.fillMixed(f64, &y, 5 * n + inc);
            if (n > 10) {
                x[2] = std.math.inf(f64);
                y[5] = -0.0;
            }
            const want = ddotModel(fuse, n, &x, inc, &y, inc);
            try bitwise.expectBits(f64, want, k(@intCast(n), &x, @intCast(inc), &y, @intCast(inc)), "ddot", n, inc);
        };
    }
}

test "zarch's complex dot ports sum in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ f32, f64 }) |F| inline for (.{ false, true }) |conj| inline for (.{ false, true }) |fuse| {
        const slot: Slot = if (F == f32) (if (conj) .cdotc_k else .cdotu_k) else if (conj) .zdotc_k else .zdotu_k;
        const k = zarch.With(fuse).entry(slot);
        var x: [2 * 3 * 140]F = undefined;
        var y: [2 * 3 * 140]F = undefined;
        for (sizes) |n| for ([_]usize{ 1, 2, 3 }) |inc| {
            check.fillMixed(F, &x, 3 * n + inc);
            check.fillMixed(F, &y, 5 * n + inc);
            const want = cdotModel(F, conj, fuse, n, &x, inc, &y, inc);
            const got = k(@intCast(n), &x, @intCast(inc), &y, @intCast(inc));
            try bitwise.expectBits(F, want[0], got.re, @tagName(slot), n, inc);
            try bitwise.expectBits(F, want[1], got.im, @tagName(slot), n, inc);
        };
    };
}
