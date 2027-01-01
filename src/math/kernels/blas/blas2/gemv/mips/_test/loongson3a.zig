//! Tests of Loongson 3R3's `gemv` ports (`../loongson3a.zig`,
//! `../zloongson3a.zig`) against scalar models of upstream's
//! `kernel/mips64/{,z}gemv_{n,t}_loongson3a.c`, bit for bit, on any machine,
//! under both contraction policies: all forms, `alpha` one or not, unit and
//! strided.

const fma = @import("../../../../fma.zig");
const util = @import("../../../../util.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const complex = @import("../../driver_complex.zig");
const real = @import("../loongson3a.zig");
const cplx = @import("../zloongson3a.zig");

const Slot = util.Slot;

/// `y[i] += alpha*a[i][j] * x[j]` (or into `y[j]` over `i` for `t`), each fused.
fn wantReal(comptime F: type, comptime fuse: bool, trans: bool, m: usize, n: usize, alpha: F, a: []const F, lda: usize, x: []const F, incx: usize, y: []F, incy: usize) void {
    for (0..n) |j| for (0..m) |i| {
        const yi = if (trans) j * incy else i * incy;
        const xi = if (trans) i * incx else j * incx;
        y[yi] = fma.madd(fuse, F, alpha * a[j * lda + i], x[xi], y[yi]);
    };
}

/// The complex term as each of upstream's loops writes it.
fn wantComplex(comptime F: type, comptime fuse: bool, f: complex.Cform, m: usize, n: usize, ar: F, ai: F, a: []const F, lda: usize, x: []const F, incx: usize, y: []F, incy: usize) void {
    const one = ar == 1 and ai == 0;
    const contiguous = if (f.trans) incx == 1 else incy == 1;
    // `+1` or `-1` per term, upstream's `OP`s by form
    const sr: F = if (f.conj == f.xconj) -1 else 1;
    const sa: F = if (f.xconj) -1 else 1;
    const sc: F = if (f.conj) -1 else 1;
    for (0..n) |j| for (0..m) |i| {
        const yk = 2 * (if (f.trans) j else i) * incy;
        const xk = 2 * (if (f.trans) i else j) * incx;
        const a0 = a[2 * (j * lda + i)];
        const a1 = a[2 * (j * lda + i) + 1];
        const x0 = x[xk];
        const x1 = x[xk + 1];
        const pr = fma.madd(fuse, F, a0, x0, sr * (a1 * x1));
        const pi = fma.madd(fuse, F, sa * a0, x1, sc * (a1 * x0));
        if (one and contiguous) {
            y[yk] = fma.madd(fuse, F, a0, x0, y[yk]);
            y[yk + 1] = fma.madd(fuse, F, sc * a1, x0, y[yk + 1]);
            y[yk + 1] = fma.madd(fuse, F, sa * a0, x1, y[yk + 1]);
            y[yk] = fma.madd(fuse, F, sr * a1, x1, y[yk]);
        } else if (one) {
            y[yk] += pr;
            y[yk + 1] += pi;
        } else {
            y[yk] += fma.madd(fuse, F, pr, ar, -(pi * ai));
            y[yk + 1] += fma.madd(fuse, F, pr, ai, pi * ar);
        }
    };
}

const incs = [_][2]usize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, 3 } };
const ms = [_]usize{ 1, 2, 3, 4, 5, 7, 9, 17 };
const ns = [_]usize{ 1, 2, 3, 5, 8 };

test "Loongson 3R3's real gemv ports add in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    inline for (.{ f32, f64 }) |F| inline for (.{ false, true }) |fuse| inline for (.{ false, true }) |trans| {
        const R = real.Real(F, fuse);
        const kern = if (trans) &R.t else &R.n;
        const lda = 20;
        var a: [lda * 8]F = undefined;
        var x: [3 * lda]F = undefined;
        var y: [3 * lda]F = undefined;
        for (ms) |m| for (ns) |n| for (incs) |inc| for ([_]F{ 1, 1.25, 0 }) |alpha| {
            check.fillMixed(F, &a, m * 31 + n);
            check.fillMixed(F, &x, m + 7 * n);
            check.fillMixed(F, &y, m * 3 + n);
            var want = y;
            if (alpha != 0) wantReal(F, fuse, trans, m, n, alpha, &a, lda, &x, inc[0], &want, inc[1]);
            var got = y;
            _ = kern(@intCast(m), @intCast(n), 0, alpha, &a, lda, &x, @intCast(inc[0]), &got, @intCast(inc[1]), &got);
            for (want, got) |w, g| try bitwise.expectBits(F, w, g, "loongson3a gemv", m * 100 + n, inc[0]);
        };
    };
}

test "Loongson 3R3's complex gemv ports add in upstream's order, bit for bit, on any machine" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const forms = .{ Slot.cgemv_n, Slot.cgemv_r, Slot.cgemv_o, Slot.cgemv_s, Slot.cgemv_t, Slot.cgemv_c, Slot.cgemv_u, Slot.cgemv_d, Slot.zgemv_n, Slot.zgemv_r, Slot.zgemv_o, Slot.zgemv_s, Slot.zgemv_t, Slot.zgemv_c, Slot.zgemv_u, Slot.zgemv_d };
    inline for (forms) |slot| inline for (.{ false, true }) |fuse| {
        const F = if (@tagName(slot)[0] == 'c') f32 else f64;
        const f = comptime complex.cform(slot);
        const C = cplx.Complex(F, f.conj, f.xconj, fuse);
        const kern = if (f.trans) &C.t else &C.n;
        const lda = 20;
        var a: [2 * lda * 8]F = undefined;
        var x: [2 * 3 * lda]F = undefined;
        var y: [2 * 3 * lda]F = undefined;
        for (ms) |m| for (ns) |n| for (incs) |inc| for ([_][2]F{ .{ 1, 0 }, .{ 1.25, -0.75 }, .{ 0, 0.5 } }) |alpha| {
            check.fillMixed(F, &a, m * 31 + n);
            check.fillMixed(F, &x, m + 7 * n);
            check.fillMixed(F, &y, m * 3 + n);
            var want = y;
            wantComplex(F, fuse, f, m, n, alpha[0], alpha[1], &a, lda, &x, inc[0], &want, inc[1]);
            var got = y;
            _ = kern(@intCast(m), @intCast(n), 0, alpha[0], alpha[1], &a, lda, &x, @intCast(inc[0]), &got, @intCast(inc[1]), &got);
            for (want, got) |w, g| try bitwise.expectBits(F, w, g, @tagName(slot), m * 100 + n, inc[0]);
        };
    };
}
