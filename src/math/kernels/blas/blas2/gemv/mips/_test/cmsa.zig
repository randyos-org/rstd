//! Tests of the MSA complex `gemv` ports (`../cmsa_n.zig`, `../cmsa_t.zig`,
//! `../zmsa_t.zig`) against scalar models of upstream's
//! `kernel/mips/{c,z}gemv_{n,t}_msa.c`, bit for bit, on any machine, under
//! both contraction policies: all eight forms, every column group and row
//! block, unit and strided.

const fma = @import("../../../../fma.zig");
const util = @import("../../../../util.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const complex = @import("../../driver_complex.zig");
const msa = @import("../msa.zig");

const Slot = util.Slot;

/// `c OP= a*b`, `OP` subtracting where `minus`.
fn step(comptime F: type, comptime fuse: bool, minus: bool, c: F, a: F, b: F) F {
    return fma.madd(fuse, F, if (minus) -a else a, b, c);
}

/// `{c,z}gemv_n_msa.c`: column groups of 4, 2, 1, `alpha*x` first; whole
/// vectors of rows take each kind of term over the group in turn, the
/// other rows each column's terms together (`cgemv`'s lone column all rows).
fn wantN(comptime F: type, comptime fuse: bool, conj: bool, xconj: bool, m: usize, n: usize, ar: F, ai: F, a: []const F, lda: usize, x: []const F, incx: usize, y: []F, incy: usize) void {
    const W = 16 / @sizeOf(F);
    const s = [5]bool{ conj == xconj, conj, xconj, !xconj, xconj };
    var j: usize = 0;
    while (j < n) {
        const g: usize = if (n - j >= 4) 4 else if (n - j >= 2) 2 else 1;
        var tr: [4]F = undefined;
        var ti: [4]F = undefined;
        for (0..g) |c| {
            const xr = x[2 * (j + c) * incx];
            const xi = x[2 * (j + c) * incx + 1];
            tr[c] = fma.madd(fuse, F, ar, xr, if (s[3]) -(ai * xi) else ai * xi);
            ti[c] = fma.madd(fuse, F, ar, xi, if (s[4]) -(ai * xr) else ai * xr);
        }
        const nv = if (F == f32 and g == 1) 0 else m - m % W;
        for (0..m) |i| {
            var yr = y[2 * i * incy];
            var yi = y[2 * i * incy + 1];
            const col = a[2 * j * lda + 2 * i ..];
            if (i < nv) {
                for (0..g) |c| yr = step(F, fuse, false, yr, tr[c], col[2 * c * lda]);
                for (0..g) |c| yr = step(F, fuse, s[0], yr, ti[c], col[2 * c * lda + 1]);
                for (0..g) |c| yi = step(F, fuse, s[1], yi, tr[c], col[2 * c * lda + 1]);
                for (0..g) |c| yi = step(F, fuse, s[2], yi, ti[c], col[2 * c * lda]);
            } else {
                for (0..g) |c| {
                    yr = step(F, fuse, false, yr, tr[c], col[2 * c * lda]);
                    yr = step(F, fuse, s[0], yr, ti[c], col[2 * c * lda + 1]);
                }
                for (0..g) |c| {
                    yi = step(F, fuse, s[1], yi, tr[c], col[2 * c * lda + 1]);
                    yi = step(F, fuse, s[2], yi, ti[c], col[2 * c * lda]);
                }
            }
            y[2 * i * incy] = yr;
            y[2 * i * incy + 1] = yi;
        }
        j += g;
    }
}

/// Row `e`'s four products into `r` (`a_r*x_r`, then `a_i*x_i` into `r2`)
/// and `m` (`a_r*x_i`, then `a_i*x_r` into `m2`).
fn terms(comptime F: type, comptime fuse: bool, s: [6]bool, col: []const F, x: []const F, incx: usize, e: usize, r: *F, m: *F, r2: *F, m2: *F) void {
    const xr = x[2 * e * incx];
    const xi = x[2 * e * incx + 1];
    r.* = step(F, fuse, false, r.*, col[2 * e], xr);
    m.* = step(F, fuse, s[1], m.*, col[2 * e], xi);
    r2.* = step(F, fuse, s[0], r2.*, col[2 * e + 1], xi);
    m2.* = step(F, fuse, s[2], m2.*, col[2 * e + 1], xr);
}

/// The scalar rows and `y += alpha * t`, as both `t` files end.
fn finish(comptime F: type, comptime fuse: bool, s: [6]bool, col: []const F, x: []const F, incx: usize, from: usize, m: usize, t0: F, t1: F, ar: F, ai: F, y: []F) void {
    var tr = t0;
    var ti = t1;
    for (from..m) |e| {
        const xr = x[2 * e * incx];
        const xi = x[2 * e * incx + 1];
        tr = step(F, fuse, false, tr, col[2 * e], xr);
        tr = step(F, fuse, s[0], tr, col[2 * e + 1], xi);
        ti = step(F, fuse, s[1], ti, col[2 * e], xi);
        ti = step(F, fuse, s[2], ti, col[2 * e + 1], xr);
    }
    y[0] = step(F, fuse, s[3], step(F, fuse, false, y[0], ar, tr), ai, ti);
    y[1] = step(F, fuse, s[5], step(F, fuse, s[4], y[1], ar, ti), ai, tr);
}

/// `cgemv_t_msa.c`: lane `l` of a column's sums over rows `i % 4 == l`, by
/// blocks of 8 rows (both halves' real terms, then imaginary) and 4.
fn wantCT(comptime fuse: bool, conj: bool, xconj: bool, m: usize, n: usize, ar: f32, ai: f32, a: []const f32, lda: usize, x: []const f32, incx: usize, y: []f32, incy: usize) void {
    const s = [6]bool{ conj == xconj, false, conj != xconj, !xconj, xconj, false };
    const nv = m - m % 4;
    for (0..n) |j| {
        const col = a[2 * j * lda ..];
        var r: [4]f32 = @splat(0);
        var mi: [4]f32 = @splat(0);
        var i: usize = 0;
        while (i < nv) {
            const h: usize = if (i + 8 <= nv) 2 else 1;
            for (0..4) |l| {
                for (0..h) |q| r[l] = step(f32, fuse, false, r[l], col[2 * (i + 4 * q + l)], x[2 * (i + 4 * q + l) * incx]);
                for (0..h) |q| r[l] = step(f32, fuse, s[0], r[l], col[2 * (i + 4 * q + l) + 1], x[2 * (i + 4 * q + l) * incx + 1]);
                for (0..h) |q| mi[l] = step(f32, fuse, s[1], mi[l], col[2 * (i + 4 * q + l)], x[2 * (i + 4 * q + l) * incx + 1]);
                for (0..h) |q| mi[l] = step(f32, fuse, s[2], mi[l], col[2 * (i + 4 * q + l) + 1], x[2 * (i + 4 * q + l) * incx]);
            }
            i += 4 * h;
        }
        const lone = n % 2 == 1 and j == n - 1;
        const tr = if (lone) (r[0] + r[2]) + (r[1] + r[3]) else ((r[0] + r[1]) + r[2]) + r[3];
        const ti = if (lone) (mi[0] + mi[2]) + (mi[1] + mi[3]) else ((mi[0] + mi[1]) + mi[2]) + mi[3];
        finish(f32, fuse, s, col, x, incx, nv, m, tr, ti, ar, ai, y[2 * j * incy ..]);
    }
}

/// `zgemv_t_msa.c`: pairs of rows; 16-row blocks into two sets of four
/// sums, then 8 rows (pairs 0, 2, 1, 3), 4 and 2 into the first pair of sums.
fn wantZT(comptime fuse: bool, conj: bool, xconj: bool, m: usize, n: usize, ar: f64, ai: f64, a: []const f64, lda: usize, x: []const f64, incx: usize, y: []f64, incy: usize) void {
    const s = [6]bool{ conj == xconj, false, conj != xconj, !xconj, xconj, false };
    for (0..n) |j| {
        const col = a[2 * j * lda ..];
        // lane `l`: sets `[set][0..4]` as `tp0r, tp0i, tp1r, tp1i`
        var t: [2][2][4]f64 = @splat(@splat(@splat(0)));
        var i: usize = 0;
        while (i + 16 <= m) : (i += 16) for (0..8) |q| for (0..2) |l| {
            const v = &t[l][(q / 2) % 2];
            terms(f64, fuse, s, col, x, incx, i + 2 * q + l, &v[0], &v[1], &v[2], &v[3]);
        };
        if (m >= 16) for (0..2) |l| for (0..2) |p| {
            t[l][0][p] = t[l][0][p] + ((t[l][0][p + 2] + t[l][1][p]) + t[l][1][p + 2]);
        };
        if (m & 8 != 0) {
            for ([_]usize{ 0, 2, 1, 3 }) |q| for (0..2) |l| {
                const v = &t[l][0];
                terms(f64, fuse, s, col, x, incx, i + 2 * q + l, &v[0], &v[1], &v[0], &v[1]);
            };
            i += 8;
        }
        if (m & 4 != 0) {
            for (0..2) |l| {
                const v = &t[l][0];
                const e0 = i + l;
                const e1 = i + 2 + l;
                v[0] = step(f64, fuse, false, v[0], col[2 * e0], x[2 * e0 * incx]);
                v[0] = step(f64, fuse, false, v[0], col[2 * e1], x[2 * e1 * incx]);
                v[0] = step(f64, fuse, s[0], v[0], col[2 * e0 + 1], x[2 * e0 * incx + 1]);
                v[0] = step(f64, fuse, s[0], v[0], col[2 * e1 + 1], x[2 * e1 * incx + 1]);
                v[1] = step(f64, fuse, s[1], v[1], col[2 * e0], x[2 * e0 * incx + 1]);
                v[1] = step(f64, fuse, s[1], v[1], col[2 * e1], x[2 * e1 * incx + 1]);
                v[1] = step(f64, fuse, s[2], v[1], col[2 * e0 + 1], x[2 * e0 * incx]);
                v[1] = step(f64, fuse, s[2], v[1], col[2 * e1 + 1], x[2 * e1 * incx]);
            }
            i += 4;
        }
        if (m & 2 != 0) {
            for (0..2) |l| {
                const v = &t[l][0];
                terms(f64, fuse, s, col, x, incx, i + l, &v[0], &v[1], &v[0], &v[1]);
            }
            i += 2;
        }
        finish(f64, fuse, s, col, x, incx, i, m, t[0][0][0] + t[1][0][0], t[0][0][1] + t[1][0][1], ar, ai, y[2 * j * incy ..]);
    }
}

const forms = .{ Slot.cgemv_n, Slot.cgemv_r, Slot.cgemv_o, Slot.cgemv_s, Slot.cgemv_t, Slot.cgemv_c, Slot.cgemv_u, Slot.cgemv_d, Slot.zgemv_n, Slot.zgemv_r, Slot.zgemv_o, Slot.zgemv_s, Slot.zgemv_t, Slot.zgemv_c, Slot.zgemv_u, Slot.zgemv_d };

test "the MSA complex gemv ports sum in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (forms) |slot| inline for (.{ false, true }) |fuse| {
        const F = if (@tagName(slot)[0] == 'c') f32 else f64;
        const f = comptime complex.cform(slot);
        const kern = msa.With(fuse).entry(slot);
        const lda = 41;
        var a: [2 * lda * 11]F = undefined;
        var x: [2 * 3 * lda]F = undefined;
        var y: [2 * 3 * lda]F = undefined;
        for ([_]usize{ 1, 2, 3, 4, 5, 7, 8, 9, 13, 16, 17, 23, 31, 32, 33, 40 }) |m| for ([_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 11 }) |n| for ([_][2]usize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, 3 } }) |inc| {
            check.fillMixed(F, &a, m * 31 + n);
            check.fillMixed(F, &x, m + 7 * n);
            check.fillMixed(F, &y, m * 3 + n);
            const alpha = [2]F{ 1.25, -0.75 };
            var want = y;
            if (f.trans) {
                if (F == f32)
                    wantCT(fuse, f.conj, f.xconj, m, n, alpha[0], alpha[1], &a, lda, &x, inc[0], &want, inc[1])
                else
                    wantZT(fuse, f.conj, f.xconj, m, n, alpha[0], alpha[1], &a, lda, &x, inc[0], &want, inc[1]);
            } else wantN(F, fuse, f.conj, f.xconj, m, n, alpha[0], alpha[1], &a, lda, &x, inc[0], &want, inc[1]);
            var got = y;
            _ = kern(@intCast(m), @intCast(n), 0, alpha[0], alpha[1], &a, lda, &x, @intCast(inc[0]), &got, @intCast(inc[1]), &got);
            for (want, got) |w, g| try bitwise.expectBits(F, w, g, @tagName(slot), m * 100 + n, inc[0]);
        };
    };
}
