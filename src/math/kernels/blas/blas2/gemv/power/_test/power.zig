//! Tests of POWER8 to 10's real `gemv` ports (`../n.zig`, `../t.zig`)
//! against scalar loops that sum as upstream's C and assembly do, bit for
//! bit, on any machine: every block, the strided paths, a second row block
//! and the last rows.

const std = @import("std");
const rstd = @import("rstd");
const fma = @import("../../../../fma.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const power = @import("../kernel.zig");

const BlasLong = types.BlasLong;
const fuse = fma.fuse;

fn madd(comptime F: type, a: F, b: F, c: F) F {
    return fma.madd(fuse, F, a, b, c);
}

/// Element `i` of a vector at stride `inc`, from its first in memory.
fn at(comptime F: type, v: []F, n: usize, inc: isize, i: usize) *F {
    const k: isize = @intCast(i);
    const base: isize = if (inc < 0) -(@as(isize, @intCast(n)) - 1) * inc else 0;
    return &v[@intCast(base + k * inc)];
}

/// `a[0]*b[0] + a[1]*b[1] + ...` as clang contracts it.
fn chain(comptime F: type, a: []const F, b: []const F) F {
    var r = madd(F, a[0], b[0], a[1] * b[1]);
    for (2..a.len) |k| r = madd(F, a[k], b[k], r);
    return r;
}

/// The column groups a driver walks: `w` columns from column `j`.
const Group = struct { j: usize, w: usize };

fn groups(buf: *[64]Group, n: usize, eights: bool, fours_then_ones: bool) []Group {
    var len: usize = 0;
    var j: usize = 0;
    const big: usize = if (eights) 8 else 4;
    while (j + big <= n) : (j += big) {
        buf[len] = .{ .j = j, .w = big };
        len += 1;
    }
    var rest = n - j;
    if (eights and rest >= 4) {
        buf[len] = .{ .j = j, .w = 4 };
        len += 1;
        j += 4;
        rest -= 4;
    }
    if (!fours_then_ones and rest >= 2) {
        buf[len] = .{ .j = j, .w = 2 };
        len += 1;
        j += 2;
        rest -= 2;
    }
    while (rest > 0) : (rest -= 1) {
        buf[len] = .{ .j = j, .w = 1 };
        len += 1;
        j += 1;
    }
    return buf[0..len];
}

/// `y` as `n.zig`'s kernels sum it: per row, the driver's column groups.
fn wantN(comptime F: type, p10: bool, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const wide = F == f64 and p10;
    var buf: [64]Group = undefined;
    const contiguous = incx == 1;
    const gs = groups(&buf, n, (F == f32 and contiguous) or wide, !contiguous);
    const m3 = m & 3;
    for (0..m - m3) |i| {
        var acc: F = if (incy == 1) at(F, y, m, incy, i).* else 0;
        for (gs) |g| {
            var xs: [8]F = undefined;
            var as: [8]F = undefined;
            for (0..g.w) |c| {
                xs[c] = at(F, x, n, incx, g.j + c).* * alpha;
                as[c] = a[i + (g.j + c) * lda];
            }
            switch (g.w) {
                1 => acc = madd(F, as[0], xs[0], acc),
                2 => acc = acc + madd(F, as[0], xs[0], as[1] * xs[1]),
                else => if (F == f32) {
                    var h: usize = 0;
                    while (h < g.w) : (h += 4) acc = acc + chain(F, as[h .. h + 4], xs[h .. h + 4]);
                } else {
                    for (0..g.w) |c| acc = @mulAdd(F, as[c], xs[c], acc);
                },
            }
        }
        const p = at(F, y, m, incy, i);
        if (incy == 1) p.* = acc else p.* += acc;
    }
    // the last rows: dot products with `x`, then `alpha`
    for (m - m3..m) |i| {
        var temp: F = 0;
        if (lda == m3 and incx == 1) {
            var j: usize = 0;
            while (j + 4 <= n) : (j += 4) {
                if (m3 == 1) temp += chain(F, a[i + j .. i + j + 4], x[j .. j + 4]) else {
                    var h: usize = 0;
                    while (h < 4) : (h += 2) temp += madd(F, a[i + (j + h) * lda], x[j + h], a[i + (j + h + 1) * lda] * x[j + h + 1]);
                }
            }
            while (j < n) : (j += 1) temp = madd(F, a[i + j * lda], x[j], temp);
        } else for (0..n) |j| {
            temp = madd(F, a[i + j * lda], at(F, x, n, incx, j).*, temp);
        }
        const p = at(F, y, m, incy, i);
        p.* = madd(F, alpha, temp, p.*);
    }
}

/// Column `j`'s sum over rows `r0..r1` for a `t` block of `w` columns.
fn sumT(comptime F: type, w: usize, r0: usize, r1: usize, a: []const F, x: []F, m: usize, incx: isize) [2]F {
    const lanes: usize = if (F == f32) 4 else 2;
    var t: [2][4]F = @splat(@splat(0));
    for (r0..r1) |i| {
        const p = i - r0;
        const xv = at(F, x, m, incx, i).*;
        if (F == f64 and w == 8) {
            t[0][p % 2] = @mulAdd(F, xv, a[i], t[0][p % 2]);
        } else if (F == f64 and w == 4) {
            t[(p / 2) % 2][p % 2] = madd(F, xv, a[i], t[(p / 2) % 2][p % 2]);
        } else if (F == f64) {
            // a step's second pair joins its first as one product
            if (p % 4 < 2) t[0][p % 2] += madd(F, xv, a[i], at(F, x, m, incx, i + 2).* * a[i + 2]);
        } else {
            t[0][p % lanes] = madd(F, xv, a[i], t[0][p % lanes]);
        }
    }
    if (F == f32) {
        const v = t[0];
        if (w >= 4) return .{ v[0] + ((v[1] + v[2]) + v[3]), 0 };
        return .{ ((v[0] + v[1]) + v[2]) + v[3], 0 };
    }
    if (w == 4) return .{ (t[0][0] + t[1][0]) + (t[0][1] + t[1][1]), 0 };
    return .{ t[0][0] + t[0][1], 0 };
}

/// `y` as `t.zig`'s kernels sum it: row blocks of `NBMAX`, each column's
/// group deciding its sums and how they reach `y`; then the last rows.
fn wantT(comptime F: type, p10: bool, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const nb_max: usize = if (F == f32) 2048 else 1024;
    var buf: [64]Group = undefined;
    const gs = groups(&buf, n, true, false);
    const m3 = m & 3;
    var r0: usize = 0;
    while (r0 < m - m3) {
        const r1 = @min(r0 + nb_max, m - m3);
        for (gs) |g| for (0..g.w) |c| {
            const j = g.j + c;
            const s = sumT(F, g.w, r0, r1, a[j * lda ..], x, m, incx)[0];
            const p = at(F, y, n, incy, j);
            const fused = F == f64 and g.w == 8 and !p10;
            const direct = g.w <= 2 or (g.w == 8 and incy == 1);
            if (direct) {
                p.* = if (fused) @mulAdd(F, alpha, s, p.*) else madd(F, alpha, s, p.*);
            } else {
                p.* += if (fused) @mulAdd(F, alpha, s, 0) else madd(F, alpha, s, 0);
            }
        };
        r0 = r1;
    }
    if (m3 == 0) return;
    var xt: [3]F = undefined;
    for (0..m3) |r| xt[r] = at(F, x, m, incx, m - m3 + r).* * alpha;
    for (0..n) |j| {
        const col = a[j * lda + m - m3 ..];
        const p = at(F, y, n, incy, j);
        p.* = if (m3 == 1) madd(F, col[0], xt[0], p.*) else p.* + chain(F, col[0..m3], xt[0..m3]);
    }
}

fn run(comptime F: type, comptime p10: bool, comptime trans: bool, m: usize, n: usize, lda: usize, incx: isize, incy: isize) !void {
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
    const k = power.Ported(p10).entry(if (F == f32) (if (trans) .sgemv_t else .sgemv_n) else if (trans) .dgemv_t else .dgemv_n);
    _ = k(@intCast(m), @intCast(n), 0, alpha, a.ptr, @intCast(lda), xp, incx, yp, incy, scratch.ptr);
    if (trans) wantT(F, p10, m, n, alpha, a, lda, x, incx, want, incy) else wantN(F, p10, m, n, alpha, a, lda, x, incx, want, incy);
    if (!bitwise.sameBits(F, want, y)) {
        std.debug.print("power gemv {s} {s} p10={} m={d} n={d} lda={d} incx={d} incy={d}\n", .{ if (trans) "t" else "n", @typeName(F), p10, m, n, lda, incx, incy });
        return error.TestUnexpectedResult;
    }
}

test "POWER8 to 10's real gemv ports sum as upstream's blocks do, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const rows = [_]usize{ 1, 2, 3, 4, 7, 8, 12, 33, 1027, 2053, 4103 };
    const cols = [_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 12, 13, 15, 16, 23 };
    inline for (.{ false, true }) |p10| inline for (.{ f32, f64 }) |F| {
        inline for (.{ false, true }) |trans| for (rows) |m| for (cols) |n| {
            try run(F, p10, trans, m, n, m + 3, 1, 1);
            if (m < 4) try run(F, p10, trans, m, n, m, 1, 1);
            if (m < 40) for ([_][2]isize{ .{ -2, 3 }, .{ 3, -2 }, .{ 1, 2 }, .{ 2, 1 } }) |inc| {
                try run(F, p10, trans, m, n, m + 3, inc[0], inc[1]);
            };
        };
        inline for (.{ false, true }) |trans| try run(F, p10, trans, 4103, 13, 4106, -2, 3);
    };
}
