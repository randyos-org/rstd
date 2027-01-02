//! Tests of POWER8 to 10's complex `gemv` ports (`../cn.zig`, `../ct.zig`)
//! against scalar loops that sum as upstream's AltiVec and MMA blocks do,
//! bit for bit, on any machine: all eight forms, every block, the strided
//! paths, a second row block and the last rows.

const std = @import("std");
const rstd = @import("rstd");
const fma = @import("../../../../fma.zig");
const types = rstd.math.kernels.blas.types;
const util = @import("../../../../util.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const complex = @import("../../driver_complex.zig");
const power = @import("../kernel.zig");

const Slot = util.Slot;
const Cform = complex.Cform;
const fuse = fma.fuse;

fn madd(comptime F: type, a: F, b: F, c: F) F {
    return fma.madd(fuse, F, a, b, c);
}

/// `a[0]*b[0] + a[1]*b[1] + ...` as clang contracts it.
fn chain(comptime F: type, a: []const F, b: []const F) F {
    var r = madd(F, a[0], b[0], a[1] * b[1]);
    for (2..a.len) |k| r = madd(F, a[k], b[k], r);
    return r;
}

/// Complex element `i` of a vector at stride `inc`, from its first in memory.
fn at(comptime F: type, v: []F, n: usize, inc: isize, i: usize) *[2]F {
    const k: isize = @intCast(i);
    const base: isize = if (inc < 0) -(@as(isize, @intCast(n)) - 1) * inc else 0;
    return @ptrCast(&v[@intCast(2 * (base + k * inc))]);
}

/// `ar*xr -+ ai*xi`, `ar*xi +- ai*xr` as the drivers' C writes them.
fn cterm(comptime F: type, same: bool, ar: F, ai: F, xr: F, xi: F) [2]F {
    return if (same)
        .{ madd(F, ar, xr, -(ai * xi)), madd(F, ar, xi, ai * xr) }
    else
        .{ madd(F, ar, xr, ai * xi), madd(F, ar, xi, -(ai * xr)) };
}

/// `y += alpha*t`, with `XCONJ` as `y_r += ar*tr + ai*ti`, `y_i -= ar*ti - ai*tr`.
fn cupdate(comptime F: type, xconj: bool, y: *[2]F, ar: F, ai: F, t: [2]F) void {
    if (xconj) {
        y[0] += madd(F, ar, t[0], ai * t[1]);
        y[1] -= madd(F, ar, t[1], -(ai * t[0]));
    } else {
        y[0] += madd(F, ar, t[0], -(ai * t[1]));
        y[1] += madd(F, ar, t[1], ai * t[0]);
    }
}

/// The column groups a driver walks: `w` columns from column `j`.
const Group = struct { j: usize, w: usize };

/// `g` columns a step; then by `4`, `2`, `1` if `x` is packed, else singly.
fn groups(buf: *[64]Group, n: usize, g: usize, packed_: bool) []Group {
    var len: usize = 0;
    var j: usize = 0;
    while (j + g <= n) : (j += g) {
        buf[len] = .{ .j = j, .w = g };
        len += 1;
    }
    for ([_]usize{ 4, 2 }) |w| {
        if (packed_ and w < g and n - j >= w) {
            buf[len] = .{ .j = j, .w = w };
            len += 1;
            j += w;
        }
    }
    while (j < n) : (j += 1) {
        buf[len] = .{ .j = j, .w = 1 };
        len += 1;
    }
    return buf[0..len];
}

/// `y` as `cn.zig`'s kernels sum it: per row, the column groups' blocks
/// into a zeroed buffer, then `add_y`; then the last rows.
fn wantN(comptime F: type, p10: bool, f: Cform, m: usize, n: usize, alpha: [2]F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const same = f.conj == f.xconj;
    const g: usize = if (F == f64 and p10) 8 else 4;
    var buf: [64]Group = undefined;
    const gs = groups(&buf, n, g, incx == 1);
    const m3 = m & 3;
    for (0..m - m3) |i| {
        var b: [2]F = .{ 0, 0 };
        for (gs) |grp| {
            // per lane `L`: `a_L*vx_r` and swapped `a*vx_i`
            var a1: [2][8]F = undefined;
            var x1: [2][8]F = undefined;
            var a2: [2][8]F = undefined;
            var x2: [2][8]F = undefined;
            var xs: [8][2]F = undefined;
            var as: [8][2]F = undefined;
            for (0..grp.w) |c| {
                const xv = at(F, x, n, incx, grp.j + c).*;
                const av = a[2 * (i + (grp.j + c) * lda) ..][0..2].*;
                xs[c] = xv;
                as[c] = av;
                const vr: [2]F = if (same) .{ xv[0], xv[0] } else .{ xv[0], -xv[0] };
                const vi: [2]F = if (same) .{ -xv[1], xv[1] } else .{ xv[1], xv[1] };
                for (0..2) |l| {
                    a1[l][c] = av[l];
                    x1[l][c] = vr[l];
                    a2[l][c] = av[1 - l];
                    x2[l][c] = vi[l];
                }
            }
            const w = grp.w;
            if (w == 8) {
                var sr: [2]F = .{ as[0][0] * xs[0][0], as[0][0] * xs[0][1] };
                var si: [2]F = .{ as[0][1] * xs[0][0], as[0][1] * xs[0][1] };
                for (1..8) |c| for (0..2) |l| {
                    sr[l] = @mulAdd(F, as[c][0], xs[c][l], sr[l]);
                    si[l] = @mulAdd(F, as[c][1], xs[c][l], si[l]);
                };
                const t: [2]F = if (same) .{ sr[0] - si[1], sr[1] + si[0] } else .{ sr[0] + si[1], sr[1] - si[0] };
                b[0] += t[0];
                b[1] += t[1];
                continue;
            }
            for (0..2) |l| {
                if (w == 1) {
                    b[l] = b[l] + madd(F, a1[l][0], x1[l][0], a2[l][0] * x2[l][0]);
                } else if (F == f64) {
                    for (0..w) |c| b[l] = madd(F, a1[l][c], x1[l][c], b[l]);
                    for (0..w) |c| b[l] = madd(F, a2[l][c], x2[l][c], b[l]);
                } else if (w == 4) {
                    b[l] = b[l] + chain(F, a1[l][0..4], x1[l][0..4]);
                    b[l] = b[l] + chain(F, a2[l][0..4], x2[l][0..4]);
                } else {
                    const pa = [4]F{ a1[l][0], a1[l][1], a2[l][0], a2[l][1] };
                    const px = [4]F{ x1[l][0], x1[l][1], x2[l][0], x2[l][1] };
                    b[l] = b[l] + chain(F, &pa, &px);
                }
            }
        }
        // `add_y`: the C's for `cgemv`, `zgemv`'s AltiVec at any stride
        const p = at(F, y, m, incy, i);
        const ar = alpha[0];
        const ai = alpha[1];
        if (F == f32) {
            p[0] += if (f.xconj) madd(F, ar, b[0], ai * b[1]) else madd(F, ar, b[0], -(ai * b[1]));
            p[1] += if (f.xconj) madd(F, -ar, b[1], ai * b[0]) else madd(F, ar, b[1], ai * b[0]);
        } else {
            const va_r: [2]F = if (f.xconj) .{ ar, -ar } else .{ ar, ar };
            const va_i: [2]F = if (f.xconj) .{ ai, ai } else .{ -ai, ai };
            for (0..2) |l| {
                p[l] = madd(F, b[l], va_r[l], p[l]);
                p[l] = madd(F, b[1 - l], va_i[l], p[l]);
            }
        }
    }
    // the last rows: sums over the columns, then `alpha`
    for (m - m3..m) |i| {
        var t: [2]F = .{ 0, 0 };
        for (0..n) |j| {
            const xv = at(F, x, n, incx, j).*;
            const v = cterm(F, same, a[2 * (i + j * lda)], a[2 * (i + j * lda) + 1], xv[0], xv[1]);
            t[0] += v[0];
            t[1] += v[1];
        }
        cupdate(F, f.xconj, at(F, y, m, incy, i), alpha[0], alpha[1], t);
    }
}

/// Column `j`'s sums over rows `r0..r1` in a `t` block of `w` columns,
/// combined by `CONJ` and `XCONJ`.
fn sumT(comptime F: type, p10: bool, same: bool, w: usize, r0: usize, r1: usize, col: []const F, x: []F, m: usize, incx: isize) [2]F {
    if (F == f32) {
        var p: [4]F = @splat(0);
        var r: [4]F = @splat(0);
        var k = r0;
        while (k < r1) : (k += 4) {
            var xv: [8]F = undefined;
            for (0..4) |h| xv[2 * h ..][0..2].* = at(F, x, m, incx, k + h).*;
            const av = col[2 * k ..][0..8];
            for (0..4) |l| {
                const sw = l ^ 1;
                p[l] += madd(F, xv[l], av[l], xv[l + 4] * av[l + 4]);
                r[l] += madd(F, xv[sw], av[l], xv[sw + 4] * av[l + 4]);
            }
        }
        if (same) return .{ p[0] - p[1] + p[2] - p[3], r[0] + r[1] + r[2] + r[3] };
        return .{ p[0] + p[1] + p[2] + p[3], r[0] - r[1] + r[2] - r[3] };
    }
    if (p10 and w == 4) {
        // even and odd rows apart, each `a_r*x` and `a_i*x` fused from zero
        var e: [2][2]F = @splat(@splat(0));
        var o: [2][2]F = @splat(@splat(0));
        for (r0..r1) |k| {
            const xv = at(F, x, m, incx, k).*;
            const s = if ((k - r0) % 2 == 0) &e else &o;
            for (0..2) |q| for (0..2) |l| {
                s[q][l] = @mulAdd(F, col[2 * k + q], xv[l], s[q][l]);
            };
        }
        var t: [2]F = undefined;
        if (same) {
            t = .{ e[0][0] - e[1][1], e[0][1] + e[1][0] };
            t[0] += o[0][0] - o[1][1];
            t[1] += o[0][1] + o[1][0];
        } else {
            t = .{ e[0][0] + e[1][1], e[0][1] - e[1][0] };
            t[0] += o[0][0] + o[1][1];
            t[1] += o[0][1] - o[1][0];
        }
        return t;
    }
    var p: [2]F = .{ 0, 0 };
    var r: [2]F = .{ 0, 0 };
    for (r0..r1) |k| {
        const xv = at(F, x, m, incx, k).*;
        for (0..2) |l| {
            p[l] = madd(F, xv[l], col[2 * k + l], p[l]);
            r[l] = madd(F, xv[1 - l], col[2 * k + l], r[l]);
        }
    }
    return if (same) .{ p[0] - p[1], r[0] + r[1] } else .{ p[0] + p[1], r[0] - r[1] };
}

/// `y` as `ct.zig`'s kernels sum it: row blocks of `NBMAX`, each column's
/// sums into `y`, through a zeroed buffer where `y` is strided; then the
/// last rows.
fn wantT(comptime F: type, p10: bool, f: Cform, m: usize, n: usize, alpha: [2]F, a: []const F, lda: usize, x: []F, incx: isize, y: []F, incy: isize) void {
    const same = f.conj == f.xconj;
    const nb_max: usize = if (F == f32) 1024 else 4096;
    var buf: [64]Group = undefined;
    const gs = groups(&buf, n, 4, incy == 1);
    const m3 = m & 3;
    var r0: usize = 0;
    while (r0 < m - m3) {
        const r1 = @min(r0 + nb_max, m - m3);
        for (gs) |g| for (0..g.w) |c| {
            const j = g.j + c;
            const t = sumT(F, p10, same, g.w, r0, r1, a[2 * j * lda ..], x, m, incx);
            const p = at(F, y, n, incy, j);
            if (incy == 1) cupdate(F, f.xconj, p, alpha[0], alpha[1], t) else {
                var b: [2]F = .{ 0, 0 };
                cupdate(F, f.xconj, &b, alpha[0], alpha[1], t);
                p[0] += b[0];
                p[1] += b[1];
            }
        };
        r0 = r1;
    }
    if (m3 == 0) return;
    for (0..n) |j| {
        var t: [2]F = .{ 0, 0 };
        for (m - m3..m) |i| {
            const xv = at(F, x, m, incx, i).*;
            const v = cterm(F, same, a[2 * (i + j * lda)], a[2 * (i + j * lda) + 1], xv[0], xv[1]);
            if (i == m - m3) t = v else {
                t[0] += v[0];
                t[1] += v[1];
            }
        }
        cupdate(F, f.xconj, at(F, y, n, incy, j), alpha[0], alpha[1], t);
    }
}

fn run(comptime slot: Slot, comptime p10: bool, m: usize, n: usize, lda: usize, incx: isize, incy: isize) !void {
    const F = if (@tagName(slot)[0] == 'c') f32 else f64;
    const f = comptime complex.cform(slot);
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
    const k = power.Ported(p10).entry(slot);
    _ = k(@intCast(m), @intCast(n), 0, alpha[0], alpha[1], a.ptr, @intCast(lda), xp, incx, yp, incy, scratch.ptr);
    if (f.trans) wantT(F, p10, f, m, n, alpha, a, lda, x, incx, want, incy) else wantN(F, p10, f, m, n, alpha, a, lda, x, incx, want, incy);
    if (!bitwise.sameBits(F, want, y)) {
        std.debug.print("power {s} p10={} m={d} n={d} lda={d} incx={d} incy={d}\n", .{ @tagName(slot), p10, m, n, lda, incx, incy });
        return error.TestUnexpectedResult;
    }
}

const slots = [_]Slot{
    .cgemv_n, .cgemv_t, .cgemv_r, .cgemv_c,
    .cgemv_o, .cgemv_u, .cgemv_s, .cgemv_d,
    .zgemv_n, .zgemv_t, .zgemv_r, .zgemv_c,
    .zgemv_o, .zgemv_u, .zgemv_s, .zgemv_d,
};

test "POWER8 to 10's complex gemv ports sum as upstream's blocks do, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const rows = [_]usize{ 1, 2, 3, 4, 7, 8, 12, 33, 1027 };
    const cols = [_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 12, 13, 15, 16, 23 };
    inline for (.{ false, true }) |p10| inline for (slots) |slot| {
        for (rows) |m| for (cols) |n| {
            try run(slot, p10, m, n, m + 3, 1, 1);
            if (m < 4) try run(slot, p10, m, n, m, 1, 1);
            if (m < 40) for ([_][2]isize{ .{ -2, 3 }, .{ 3, -2 }, .{ 1, 2 }, .{ 2, 1 } }) |inc| {
                try run(slot, p10, m, n, m + 3, inc[0], inc[1]);
            };
        };
        try run(slot, p10, 4103, 13, 4106, -2, 3);
        try run(slot, p10, 4103, 23, 4103, 1, 1);
    };
}
