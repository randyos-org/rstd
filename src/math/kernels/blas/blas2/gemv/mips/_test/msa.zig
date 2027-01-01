//! Tests of the MSA real `gemv` ports (`../msa.zig`) against scalar models
//! of upstream's `kernel/mips/{s,d}gemv_{n,t}_msa.c`, bit for bit, on any
//! machine, under both contraction policies: every column group, the vector
//! and scalar rows, and the strided paths.

const std = @import("std");
const fma = @import("../../../../fma.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const msa = @import("../msa.zig");

/// `y` as upstream's `gemv_n` leaves it: each element takes the columns in order.
fn wantN(comptime F: type, comptime fuse: bool, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []const F, incx: usize, y: []F, incy: usize) void {
    for (0..n) |j| {
        const t = alpha * x[j * incx];
        for (0..m) |i| y[i * incy] = fma.madd(fuse, F, t, a[j * lda + i], y[i * incy]);
    }
}

/// `y` as upstream's `gemv_t` leaves it: 8-, 4- and 2-column groups by the
/// bits of `n` sum by vector lanes, then the scalar rows; an odd last
/// column by scalars.
fn wantT(comptime F: type, comptime fuse: bool, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []const F, incx: usize, y: []F, incy: usize) void {
    const W = 16 / @sizeOf(F);
    for (0..n) |j| {
        const col = a[j * lda ..];
        var t: F = 0;
        if (n & 1 != 0 and j == n - 1) {
            for (0..m) |i| t = fma.madd(fuse, F, col[i], x[i * incx], t);
        } else {
            var lane: [4]F = @splat(0);
            const nv = m / W * W;
            for (0..nv) |i| lane[i % W] = fma.madd(fuse, F, x[i * incx], col[i], lane[i % W]);
            const in_pair = n & 2 != 0 and j >= n - (n & 1) - 2;
            t = if (W == 2) lane[0] + lane[1] else if (in_pair) (lane[0] + lane[2]) + (lane[1] + lane[3]) else ((lane[0] + lane[1]) + lane[2]) + lane[3];
            for (nv..m) |i| t = fma.madd(fuse, F, col[i], x[i * incx], t);
        }
        y[j * incy] = fma.madd(fuse, F, alpha, t, y[j * incy]);
    }
}

test "the MSA real gemv ports sum in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ f32, f64 }) |F| inline for (.{ false, true }) |fuse| {
        const E = msa.With(fuse);
        const kn = E.entry(if (F == f32) .sgemv_n else .dgemv_n);
        const kt = E.entry(if (F == f32) .sgemv_t else .dgemv_t);
        var a: [40 * 37]F = undefined;
        var x: [3 * 40]F = undefined;
        var y: [3 * 40]F = undefined;
        var want: [3 * 40]F = undefined;
        for ([_]usize{ 1, 2, 3, 4, 5, 7, 8, 9, 13, 17, 36 }) |m| for ([_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 11, 15, 16, 37 }) |n| for ([_][2]usize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, 3 } }) |inc| {
            const lda = 40;
            check.fillMixed(F, &a, m * 31 + n);
            check.fillMixed(F, &x, m + 7 * n);
            check.fillMixed(F, &y, m * 3 + n);
            const alpha: F = 1.25;
            // n: x has n elements, y m
            want = y;
            wantN(F, fuse, m, n, alpha, &a, lda, &x, inc[0], &want, inc[1]);
            var got = y;
            _ = kn(@intCast(m), @intCast(n), 0, alpha, &a, lda, &x, @intCast(inc[0]), &got, @intCast(inc[1]), &got);
            for (want, got) |w, g| try bitwise.expectBits(F, w, g, "gemv_n", m * 100 + n, inc[0]);
            // t: x has m elements, y n
            want = y;
            wantT(F, fuse, m, n, alpha, &a, lda, &x, inc[0], &want, inc[1]);
            got = y;
            _ = kt(@intCast(m), @intCast(n), 0, alpha, &a, lda, &x, @intCast(inc[0]), &got, @intCast(inc[1]), &got);
            for (want, got) |w, g| try bitwise.expectBits(F, w, g, "gemv_t", m * 100 + n, inc[0]);
        };
    };
}
