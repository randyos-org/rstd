//! Tests of zarch's real `gemv` ports (`../real.zig`) against scalar loops
//! that sum as upstream's C and assembly do, bit for bit, on any machine,
//! under both contraction policies: every block, the strided paths, a
//! second row block and the last rows.

const std = @import("std");
const rstd = @import("rstd");
const fma = @import("../../../../fma.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const real = @import("../real.zig");

const BlasLong = types.BlasLong;
const nb_max = 2048;

/// Element `i` of a vector at stride `inc`, from its first in memory.
fn at(comptime F: type, v: []F, n: usize, inc: isize, i: usize) *F {
    const k: isize = @intCast(i);
    const base: isize = if (inc < 0) -(@as(isize, @intCast(n)) - 1) * inc else 0;
    return &v[@intCast(base + k * inc)];
}

/// `a[0]*b[0] + a[1]*b[1] + ...` with the first product fused into the
/// second, each later one into the sum.
fn chain(comptime F: type, comptime fuse: bool, a: []const F, b: []const F) F {
    var r = fma.madd(fuse, F, a[0], b[0], a[1] * b[1]);
    for (2..a.len) |k| r = fma.madd(fuse, F, a[k], b[k], r);
    return r;
}

/// `gemv_n`: per row, every column fused in turn (any grouping sums alike);
/// a strided `y` takes the row's sum from zero.
fn wantN(comptime F: type, comptime fuse: bool, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const m3 = m & 3;
    for (0..m - m3) |i| {
        var acc: F = if (incy == 1) at(F, y, m, incy, i).* else 0;
        for (0..n) |j| acc = @mulAdd(F, a[i + j * lda], at(F, x, n, incx, j).* * alpha, acc);
        const p = at(F, y, m, incy, i);
        if (incy == 1) p.* = acc else p.* += acc;
    }
    for (m - m3..m) |i| {
        var temp: F = 0;
        if (lda == m3 and incx == 1) {
            var j: usize = 0;
            while (j + 4 <= n) : (j += 4) {
                if (m3 == 1) temp += chain(F, fuse, a[i + j .. i + j + 4], x[j .. j + 4]) else {
                    var h: usize = 0;
                    while (h < 4) : (h += 2) temp += fma.madd(fuse, F, a[i + (j + h) * lda], x[j + h], a[i + (j + h + 1) * lda] * x[j + h + 1]);
                }
            }
            while (j < n) : (j += 1) temp = fma.madd(fuse, F, a[i + j * lda], x[j], temp);
        } else for (0..n) |j| {
            temp = fma.madd(fuse, F, a[i + j * lda], at(F, x, n, incx, j).*, temp);
        }
        const p = at(F, y, m, incy, i);
        p.* = fma.madd(fuse, F, alpha, temp, p.*);
    }
}

/// A `t` block's sum of column `col` over rows `r0..r1`: `s` sums of the
/// 128-byte steps, then the shorter ones, then the lanes.
fn sumT(comptime F: type, s: usize, r0: usize, r1: usize, col: []const F, x: []F, m: usize, incx: isize) F {
    const W = 16 / @sizeOf(F);
    const r: usize = if (F == f64) 2 else 1;
    var acc: [8][4]F = @splat(@splat(0));
    const len = r1 - r0;
    const main = len - len % (8 * W);
    for (0..len) |p| {
        const q = p / W;
        const set = if (p < main) q % s else (q - main / W) % r;
        acc[set][p % W] = @mulAdd(F, at(F, x, m, incx, r0 + p).*, col[r0 + p], acc[set][p % W]);
    }
    var t = acc[0];
    for (1..s) |k| for (0..W) |l| {
        t[l] += acc[k][l];
    };
    return if (W == 2) t[0] + t[1] else (t[0] + t[1]) + (t[2] + t[3]);
}

/// `gemv_t`: row blocks of `NBMAX`, each column's block width deciding its
/// sums and how they reach `y`; then the last rows.
fn wantT(comptime F: type, comptime fuse: bool, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const m3 = m & 3;
    const n4 = n - n % 4;
    var r0: usize = 0;
    while (r0 < m - m3) {
        const r1 = @min(r0 + nb_max, m - m3);
        for (0..n) |j| {
            const w: usize = if (j < n4) 4 else if (n & 2 != 0 and j < n4 + 2) 2 else 1;
            const s: usize = switch (w) {
                4 => 2,
                2 => 4,
                else => 8,
            };
            const sum = sumT(F, s, r0, r1, a[j * lda ..], x, m, incx);
            const p = at(F, y, n, incy, j);
            p.* = if (w == 4 and incy == 1) @mulAdd(F, sum, alpha, p.*) else fma.madd(fuse, F, sum, alpha, p.*);
        }
        r0 = r1;
    }
    if (m3 == 0) return;
    var xt: [3]F = undefined;
    for (0..m3) |k| xt[k] = at(F, x, m, incx, m - m3 + k).* * alpha;
    for (0..n) |j| {
        const col = a[j * lda + m - m3 ..];
        const p = at(F, y, n, incy, j);
        p.* = if (m3 == 1) fma.madd(fuse, F, col[0], xt[0], p.*) else p.* + chain(F, fuse, col[0..m3], xt[0..m3]);
    }
}

fn run(comptime F: type, comptime fuse: bool, comptime trans: bool, m: usize, n: usize, lda: usize, incx: isize, incy: isize) !void {
    const al = std.testing.allocator;
    const lx = if (trans) m else n;
    const ly = if (trans) n else m;
    const a = try al.alloc(F, lda * n);
    defer al.free(a);
    const x = try al.alloc(F, lx * @abs(incx));
    defer al.free(x);
    const y = try al.alloc(F, ly * @abs(incy));
    defer al.free(y);
    const want = try al.alloc(F, y.len);
    defer al.free(want);
    const scratch = try al.alloc(F, m + n + 64);
    defer al.free(scratch);
    check.fillMixed(F, a, m + 2 * n);
    check.fillMixed(F, x, 7 + m);
    check.fillMixed(F, y, 11 + n);
    y[0] = -0.0;
    @memcpy(want, y);
    const alpha: F = -1.25;
    const xp = if (incx < 0) x.ptr + (lx - 1) * @abs(incx) else x.ptr;
    const yp = if (incy < 0) y.ptr + (ly - 1) * @abs(incy) else y.ptr;
    const k = real.Kernels(fuse).entry(if (F == f32) (if (trans) .sgemv_t else .sgemv_n) else if (trans) .dgemv_t else .dgemv_n);
    _ = k(@intCast(m), @intCast(n), 0, alpha, a.ptr, @intCast(lda), xp, incx, yp, incy, scratch.ptr);
    if (trans) wantT(F, fuse, m, n, alpha, a, lda, x, incx, want, incy) else wantN(F, fuse, m, n, alpha, a, lda, x, incx, want, incy);
    if (!bitwise.sameBits(F, want, y)) {
        std.debug.print("zarch gemv {s} {s} fuse={} m={d} n={d} lda={d} incx={d} incy={d}\n", .{ if (trans) "t" else "n", @typeName(F), fuse, m, n, lda, incx, incy });
        return error.TestUnexpectedResult;
    }
}

test "zarch's real gemv ports sum as upstream's blocks do, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const rows = [_]usize{ 1, 2, 3, 4, 7, 8, 12, 16, 33, 68, 1027, 2053 };
    const cols = [_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 13 };
    inline for (.{ false, true }) |fuse| inline for (.{ f32, f64 }) |F| {
        inline for (.{ false, true }) |trans| for (rows) |m| for (cols) |n| {
            try run(F, fuse, trans, m, n, m + 3, 1, 1);
            if (m < 4) try run(F, fuse, trans, m, n, m, 1, 1);
            if (m < 70) for ([_][2]isize{ .{ -2, 3 }, .{ 3, -2 }, .{ 1, 2 }, .{ 2, 1 } }) |inc| {
                try run(F, fuse, trans, m, n, m + 3, inc[0], inc[1]);
            };
        };
        inline for (.{ false, true }) |trans| try run(F, fuse, trans, 4103, 6, 4106, -2, 3);
    };
}
