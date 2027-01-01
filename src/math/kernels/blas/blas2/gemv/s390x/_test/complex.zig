//! Tests of zarch's complex `gemv` ports (`../complex.zig`) against scalar
//! loops that sum as upstream's C and assembly do, bit for bit, on any
//! machine, under both contraction policies: all eight forms, every block,
//! the strided paths, a second row block and the last rows.

const std = @import("std");
const fma = @import("../../../../fma.zig");
const util = @import("../../../../util.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const driver = @import("../../driver_complex.zig");
const complex = @import("../complex.zig");

const Slot = util.Slot;
const Cform = driver.Cform;

/// Complex element `i` of a vector at stride `inc`, from its first in memory.
fn at(comptime F: type, v: []F, n: usize, inc: isize, i: usize) *[2]F {
    const k: isize = @intCast(i);
    const base: isize = if (inc < 0) -(@as(isize, @intCast(n)) - 1) * inc else 0;
    return @ptrCast(&v[@intCast(2 * (base + k * inc))]);
}

/// `x` signed by `CONJ` and `XCONJ`.
fn signed(comptime F: type, same: bool, x: [2]F) [2]F {
    return if (same) .{ -x[1], x[0] } else .{ x[1], -x[0] };
}

/// The blocks' `alpha`: `t*va_r`, then swapped `t*va_i`, fused into `y`.
fn scale(comptime F: type, xconj: bool, y: [2]F, ar: F, ai: F, t: [2]F) [2]F {
    const va_r: [2]F = if (xconj) .{ ar, -ar } else .{ ar, ar };
    const va_i: [2]F = if (xconj) .{ ai, ai } else .{ -ai, ai };
    var r: [2]F = undefined;
    for (0..2) |l| r[l] = @mulAdd(F, t[1 - l], va_i[l], @mulAdd(F, t[l], va_r[l], y[l]));
    return r;
}

/// The drivers' C for one element, `ar*xr -+ ai*xi`, `ar*xi +- ai*xr`.
fn cterm(comptime F: type, comptime fuse: bool, same: bool, ar: F, ai: F, xr: F, xi: F) [2]F {
    return if (same)
        .{ fma.madd(fuse, F, ar, xr, -(ai * xi)), fma.madd(fuse, F, ar, xi, ai * xr) }
    else
        .{ fma.madd(fuse, F, ar, xr, ai * xi), fma.madd(fuse, F, ar, xi, -(ai * xr)) };
}

/// The drivers' C `y += alpha*t`, with `XCONJ` the conjugate's.
fn cupdate(comptime F: type, comptime fuse: bool, xconj: bool, y: *[2]F, ar: F, ai: F, t: [2]F) void {
    if (xconj) {
        y[0] += fma.madd(fuse, F, ar, t[0], ai * t[1]);
        y[1] -= fma.madd(fuse, F, ar, t[1], -(ai * t[0]));
    } else {
        y[0] += fma.madd(fuse, F, ar, t[0], -(ai * t[1]));
        y[1] += fma.madd(fuse, F, ar, t[1], ai * t[0]);
    }
}

/// The last rows of either form: per element of `y`, the C's sum from zero.
fn tail(comptime F: type, comptime fuse: bool, f: Cform, m: usize, n: usize, alpha: [2]F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const same = f.conj == f.xconj;
    const m3 = m & 3;
    const outer = if (f.trans) n else m3;
    for (0..outer) |o| {
        var t: [2]F = .{ 0, 0 };
        const inner = if (f.trans) m3 else n;
        for (0..inner) |k| {
            const i = if (f.trans) m - m3 + k else m - m3 + o;
            const j = if (f.trans) o else k;
            const xv = at(F, x, if (f.trans) m else n, incx, if (f.trans) i else j).*;
            const v = cterm(F, fuse, same, a[2 * (i + j * lda)], a[2 * (i + j * lda) + 1], xv[0], xv[1]);
            if (f.trans and k == 0) t = v else {
                t[0] += v[0];
                t[1] += v[1];
            }
        }
        const p = if (f.trans) at(F, y, n, incy, o) else at(F, y, m, incy, m - m3 + o);
        cupdate(F, fuse, f.xconj, p, alpha[0], alpha[1], t);
    }
}

/// `gemv_n`: per row, every column's `ar*x` and `ai*xs` fused in turn from
/// zero (any grouping sums alike), then `add_y`.
fn wantN(comptime F: type, comptime fuse: bool, f: Cform, m: usize, n: usize, alpha: [2]F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const same = f.conj == f.xconj;
    for (0..m - (m & 3)) |i| {
        var b: [2]F = .{ 0, 0 };
        for (0..n) |j| {
            const xv = at(F, x, n, incx, j).*;
            const xs = signed(F, same, xv);
            const av = a[2 * (i + j * lda) ..][0..2];
            for (0..2) |l| b[l] = @mulAdd(F, av[1], xs[l], @mulAdd(F, av[0], xv[l], b[l]));
        }
        const p = at(F, y, m, incy, i);
        if (incy == 1) {
            p.* = scale(F, f.xconj, p.*, alpha[0], alpha[1], b);
        } else {
            // `add_y`'s C: `alpha*src` by the C, then added
            const ar = alpha[0];
            const ai = alpha[1];
            p[0] += if (f.xconj) fma.madd(fuse, F, ar, b[0], ai * b[1]) else fma.madd(fuse, F, ar, b[0], -(ai * b[1]));
            p[1] += if (f.xconj) fma.madd(fuse, F, -ar, b[1], ai * b[0]) else fma.madd(fuse, F, ar, b[1], ai * b[0]);
        }
    }
    tail(F, fuse, f, m, n, alpha, a, lda, x, incx, y, incy);
}

/// `gemv_t`: row blocks of `NBMAX`; per column, the sums of `ar*x` and of
/// `ai*xs` (`cgemv`'s even and odd rows apart) added, then `alpha` into `y`,
/// through a zeroed buffer where `y` is strided; then the last rows.
fn wantT(comptime F: type, comptime fuse: bool, f: Cform, m: usize, n: usize, alpha: [2]F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const same = f.conj == f.xconj;
    const nb_max: usize = if (F == f32) 2048 else 1024;
    const lanes: usize = if (F == f32) 2 else 1;
    const m3 = m & 3;
    var r0: usize = 0;
    while (r0 < m - m3) {
        const r1 = @min(r0 + nb_max, m - m3);
        for (0..n) |j| {
            var p: [2][2]F = @splat(@splat(0));
            var q: [2][2]F = @splat(@splat(0));
            for (r0..r1) |k| {
                const xv = at(F, x, m, incx, k).*;
                const xs = signed(F, same, xv);
                const av = a[2 * (k + j * lda) ..][0..2];
                const h = (k - r0) % lanes;
                for (0..2) |l| {
                    p[h][l] = @mulAdd(F, av[0], xv[l], p[h][l]);
                    q[h][l] = @mulAdd(F, av[1], xs[l], q[h][l]);
                }
            }
            var t: [2]F = undefined;
            for (0..2) |l| t[l] = if (lanes == 1) p[0][l] + q[0][l] else (p[0][l] + q[0][l]) + (p[1][l] + q[1][l]);
            const ptr = at(F, y, n, incy, j);
            if (incy == 1) ptr.* = scale(F, f.xconj, ptr.*, alpha[0], alpha[1], t) else {
                const b = scale(F, f.xconj, .{ 0, 0 }, alpha[0], alpha[1], t);
                ptr[0] += b[0];
                ptr[1] += b[1];
            }
        }
        r0 = r1;
    }
    tail(F, fuse, f, m, n, alpha, a, lda, x, incx, y, incy);
}

fn run(comptime slot: Slot, comptime fuse: bool, m: usize, n: usize, lda: usize, incx: isize, incy: isize) !void {
    const F = if (@tagName(slot)[0] == 'c') f32 else f64;
    const f = comptime driver.cform(slot);
    const al = std.testing.allocator;
    const lx = if (f.trans) m else n;
    const ly = if (f.trans) n else m;
    const a = try al.alloc(F, 2 * lda * n);
    defer al.free(a);
    const x = try al.alloc(F, 2 * lx * @abs(incx));
    defer al.free(x);
    const y = try al.alloc(F, 2 * ly * @abs(incy));
    defer al.free(y);
    const want = try al.alloc(F, y.len);
    defer al.free(want);
    const scratch = try al.alloc(F, 2 * m + 64);
    defer al.free(scratch);
    check.fillMixed(F, a, m + 2 * n);
    check.fillMixed(F, x, 7 + m);
    check.fillMixed(F, y, 11 + n);
    y[0] = -0.0;
    @memcpy(want, y);
    const alpha = [2]F{ -1.25, 0.75 };
    const xp = if (incx < 0) x.ptr + 2 * (lx - 1) * @abs(incx) else x.ptr;
    const yp = if (incy < 0) y.ptr + 2 * (ly - 1) * @abs(incy) else y.ptr;
    const k = complex.Kernels(fuse).entry(slot);
    _ = k(@intCast(m), @intCast(n), 0, alpha[0], alpha[1], a.ptr, @intCast(lda), xp, incx, yp, incy, scratch.ptr);
    if (f.trans) wantT(F, fuse, f, m, n, alpha, a, lda, x, incx, want, incy) else wantN(F, fuse, f, m, n, alpha, a, lda, x, incx, want, incy);
    if (!bitwise.sameBits(F, want, y)) {
        std.debug.print("zarch {s} fuse={} m={d} n={d} lda={d} incx={d} incy={d}\n", .{ @tagName(slot), fuse, m, n, lda, incx, incy });
        return error.TestUnexpectedResult;
    }
}

const slots = [_]Slot{
    .cgemv_n, .cgemv_t, .cgemv_r, .cgemv_c,
    .cgemv_o, .cgemv_u, .cgemv_s, .cgemv_d,
    .zgemv_n, .zgemv_t, .zgemv_r, .zgemv_c,
    .zgemv_o, .zgemv_u, .zgemv_s, .zgemv_d,
};

test "zarch's complex gemv ports sum as upstream's blocks do, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const rows = [_]usize{ 1, 2, 3, 4, 7, 8, 12, 33, 1027 };
    const cols = [_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 13 };
    inline for (.{ false, true }) |fuse| inline for (slots) |slot| {
        for (rows) |m| for (cols) |n| {
            try run(slot, fuse, m, n, m + 3, 1, 1);
            if (m < 4) try run(slot, fuse, m, n, m, 1, 1);
            if (m < 40) for ([_][2]isize{ .{ -2, 3 }, .{ 3, -2 }, .{ 1, 2 }, .{ 2, 1 } }) |inc| {
                try run(slot, fuse, m, n, m + 3, inc[0], inc[1]);
            };
        };
        try run(slot, fuse, 4103, 6, 4106, -2, 3);
        try run(slot, fuse, 2053, 7, 2053, 1, 1);
    };
}
