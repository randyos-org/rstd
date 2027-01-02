//! The multishift QR from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `multishift_qr` of `faer/src/linalg/evd/schur/`'s `real_schur.rs` and
//! `complex_schur.rs` (LAPACK's `xLAQR0`), one generic form, with
//! `schur/mod.rs`'s `SchurParams` defaults: each pass an aggressive early
//! deflation of the active block's trailing window (`schur_deflate.zig`),
//! then, unless it deflated enough, a sweep of the undeflated eigenvalues as
//! shifts (`schur_sweep.zig`); `lahqr` below `blocking_threshold`.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const scratch_arena = @import("scratch_arena.zig");
const real_schur = @import("real_schur.zig");
const complex_schur = @import("complex_schur.zig");
const schur_sweep = @import("schur_sweep.zig");
const schur_deflate = @import("schur_deflate.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Mat = ops.Mat;
const Error = ops.Error;
pub const Values = schur_deflate.Values;

/// `SchurParams::auto`'s `blocking_threshold`: `lahqr` below it.
pub const blocking_threshold = 75;

/// Where `geev` and `gees` take it, where it passed `lahqr` on the Intel Mac
/// (faer's 75 is `blocking_threshold`; #927, #930, #934, with the arena):
/// real from 150 (f64 0.85 times `lahqr`'s speed at 125, 1.07 at 150, 1.36
/// at 200; f32 0.85, 0.99, 1.44), complex from 100 (Complex64 0.79 at 75,
/// 1.03 at 100, 1.28 at 150; Complex32 1.55, 1.79, 2.65).
pub fn routeFrom(comptime T: type) usize {
    return if (isComplex(T)) 100 else 150;
}

/// `nibble_threshold`: the percent of the deflation window that, deflated,
/// skips the sweep.
pub const nibble_threshold = 50;

/// `default_recommended_shift_count`.
pub fn shiftCount(n: usize) usize {
    if (n < 30) return 2;
    if (n < 60) return 4;
    if (n < 150) return 12;
    if (n < 590) return 32;
    if (n < 3000) return 64;
    if (n < 6000) return 128;
    return 256;
}

/// `default_recommended_deflation_window`.
pub fn deflationWindow(n: usize) usize {
    if (n < 30) return 2;
    if (n < 60) return 4;
    if (n < 150) return 10;
    if (n < 590) {
        const f: f64 = @floatFromInt(n);
        return @intFromFloat(f / @log2(f));
    }
    if (n < 3000) return 96;
    if (n < 6000) return 192;
    return 384;
}

/// `lahqr` of `T`'s kind (real or complex), `w` its eigenvalues.
pub fn lahqr(io: Io, comptime T: type, want_t: bool, a: Mat(T), z: ?Mat(T), w: Values(T), ilo: usize, ihi: usize) usize {
    if (comptime isComplex(T)) return complex_schur.lahqr(T, want_t, a, z, w, ilo, ihi);
    return real_schur.lahqr(io, T, want_t, a, z, w.re, w.im, ilo, ihi);
}

/// `multishift_qr`: as `lahqr` (the same arguments and result: 0, or
/// `INFO` when the iterations run out), by multishift sweeps from
/// `blocking_threshold`. `a`'s strictly lower part past the subdiagonal is
/// workspace: unspecified after.
pub fn multishift(al: Allocator, io: Io, comptime T: type, want_t: bool, a: Mat(T), z: ?Mat(T), w: Values(T), ilo: usize, ihi: usize) Error!usize {
    const F = Float(T);
    const n = a.rows;
    const nh = ihi - ilo;
    const non_convergence_limit_window = 5;
    const non_convergence_limit_shift = 6;
    const dat1: F = 0.75;
    const dat2: F = -0.4375;
    const nmin = @max(15, blocking_threshold);
    if (n < nmin) return lahqr(io, T, want_t, a, z, w, ilo, ihi);
    if (nh == 0) return 0;
    // the sweeps' and AED's temporaries, `gemm`'s packing among them, from one
    // arena: freed last first, they reuse its memory, where an allocation per
    // call cost more than the products at small n (#934)
    var arena = scratch_arena.init(&al);
    defer arena.deinit();
    const scratch = arena.allocator();
    const nsr = @max(@min(shiftCount(n), (n -| 3) / 6, nh - 1) / 2 * 2, 2);
    const nwr = @min(@max(deflationWindow(n), 2), (n -| 1) / 3, nh);
    const nw_max = (n - 3) / 3;
    const itmax = ops.iterLimit(30 * @max(10, nh));
    var k_defl: usize = 0;
    var istop = ihi;
    var nw: usize = 0;
    var iter: usize = 0;
    while (iter <= itmax) : (iter += 1) {
        if (iter == itmax) return istop;
        if (ilo + 1 >= istop) {
            if (ilo + 1 == istop) set(T, w, ilo, a.get(ilo, ilo));
            break;
        }
        var istart = ilo;
        var i = istop - 1;
        while (i > ilo) : (i -= 1) {
            if (ops.isZero(T, a.get(i, i - 1))) {
                istart = i;
                break;
            }
        }
        const h = istop - istart;
        const nwupbd = @min(h, nw_max);
        nw = if (k_defl < non_convergence_limit_window) @min(nwupbd, nwr) else @min(nwupbd, 2 * nw);
        if (h <= 4) nw = h;
        if (nw < nw_max) {
            if (nw + 1 >= h) nw = h;
            const kwtop = istop - nw;
            if (kwtop > istart + 2 and ops.abs1(T, a.get(kwtop, kwtop - 1)) > ops.abs1(T, a.get(kwtop - 1, kwtop - 2))) nw += 1;
        }
        const d = try schur_deflate.deflate(scratch, io, T, want_t, a, z, w, istart, istop, nw);
        istop -= d.nd;
        if (d.nd > 0) k_defl = 0;
        if (d.nd > 0 and (100 * d.nd > nwr * nibble_threshold or istop - istart <= @min(nmin, nw_max))) continue;
        k_defl += 1;
        var ns = @min(h - 1, @min(@max(2, d.ns), nsr)) / 2 * 2;
        var i_shifts = istop - d.ns;
        if (k_defl % non_convergence_limit_shift == 0) {
            // exceptional shifts
            var k = istop - 1;
            while (k > i_shifts) : (k -|= 2) {
                if (k >= ilo + 2) {
                    const ss = ops.abs1(T, a.get(k, k - 1)) + ops.abs1(T, a.get(k - 1, k - 2));
                    const aa = ops.add(T, ops.scalar(T, dat1 * ss), a.get(k, k));
                    setPair(T, w, k - 1, eig22(T, aa, ops.scalar(T, ss), ops.scalar(T, dat2 * ss), aa));
                } else {
                    set(T, w, k, a.get(k, k));
                    set(T, w, k - 1, a.get(k, k));
                }
                if (k < 2) break;
            }
        } else {
            if (d.ns <= ns / 2) {
                // too few shifts left: the trailing `ns` square's eigenvalues, copied
                // to the workspace first as `dlaqr0.f` does (faer's reads it as it lies)
                const temp = a.sub(n - ns, 0, ns, ns);
                temp.copyFrom(a.sub(istop - ns, istop - ns, ns, ns));
                const ierr = lahqr(io, T, false, temp, null, part(T, w, istop - ns, istop), 0, ns);
                ns -= ierr;
                if (ns < 2) {
                    setPair(T, w, istop - 2, eig22(T, a.get(istop - 2, istop - 2), a.get(istop - 2, istop - 1), a.get(istop - 1, istop - 2), a.get(istop - 1, istop - 1)));
                    ns = 2;
                }
                i_shifts = istop - ns;
            }
            sortByModulus(T, part(T, w, i_shifts, istop));
            pairConjugates(T, part(T, w, i_shifts, istop));
            if (ns > 1 and ns % 2 == 1) ns -= 1;
            i_shifts = istop - ns;
        }
        if (comptime !isComplex(T)) {
            if (ns == 2 and w.im[i_shifts] == 0) {
                // two real shifts: the one nearer `a(istop - 1, istop - 1)` twice
                const last = a.get(istop - 1, istop - 1);
                if (@abs(w.re[i_shifts] - last) < @abs(w.re[i_shifts + 1] - last)) {
                    w.re[i_shifts + 1] = w.re[i_shifts];
                    w.im[i_shifts + 1] = w.im[i_shifts];
                } else {
                    w.re[i_shifts] = w.re[i_shifts + 1];
                    w.im[i_shifts] = w.im[i_shifts + 1];
                }
            }
        }
        const sh = part(T, w, i_shifts, i_shifts + ns);
        const shifts: schur_sweep.Shifts(T) = if (comptime isComplex(T)) sh else .{ .re = sh.re, .im = sh.im };
        try schur_sweep.sweep(scratch, io, T, want_t, a, z, shifts, istart, istop);
    }
    return 0;
}

/// `lahqr_eig22` of `T`'s kind: real `(re, im)` pairs, complex values.
fn eig22(comptime T: type, a00: T, a01: T, a10: T, a11: T) if (isComplex(T)) [2]T else [2][2]Float(T) {
    if (comptime isComplex(T)) return complex_schur.eig22(T, a00, a01, a10, a11);
    return real_schur.eig22(T, a00, a01, a10, a11);
}

/// `w[lo..hi]`.
fn part(comptime T: type, w: Values(T), lo: usize, hi: usize) Values(T) {
    return if (comptime isComplex(T)) w[lo..hi] else .{ .re = w.re[lo..hi], .im = w.im[lo..hi] };
}

/// A real value (imaginary part 0) or a complex one at `i`.
fn set(comptime T: type, w: Values(T), i: usize, x: T) void {
    if (comptime isComplex(T)) {
        w[i] = x;
    } else {
        w.re[i] = x;
        w.im[i] = 0;
    }
}

/// `eig22`'s two values at `i` and `i + 1`.
fn setPair(comptime T: type, w: Values(T), i: usize, e: if (isComplex(T)) [2]T else [2][2]Float(T)) void {
    if (comptime isComplex(T)) {
        w[i] = e[0];
        w[i + 1] = e[1];
    } else {
        w.re[i] = e[0][0];
        w.im[i] = e[0][1];
        w.re[i + 1] = e[1][0];
        w.im[i + 1] = e[1][1];
    }
}

fn len(comptime T: type, w: Values(T)) usize {
    return if (comptime isComplex(T)) w.len else w.re.len;
}

/// `|re| + |im|` of value `i`.
fn size(comptime T: type, w: Values(T), i: usize) Float(T) {
    return if (comptime isComplex(T)) ops.abs1(T, w[i]) else @abs(w.re[i]) + @abs(w.im[i]);
}

/// The imaginary part of value `i`.
fn imag(comptime T: type, w: Values(T), i: usize) Float(T) {
    return if (comptime isComplex(T)) w[i].im else w.im[i];
}

fn swap(comptime T: type, w: Values(T), i: usize, j: usize) void {
    if (comptime isComplex(T)) {
        mem.swap(T, &w[i], &w[j]);
    } else {
        mem.swap(T, &w.re[i], &w.re[j]);
        mem.swap(T, &w.im[i], &w.im[j]);
    }
}

/// Faer's bubble sort of the shifts by `|re| + |im|`, largest first.
fn sortByModulus(comptime T: type, w: Values(T)) void {
    var sorted = false;
    var k = len(T, w);
    while (!sorted and k > 0) : (k -= 1) {
        sorted = true;
        for (0..k -| 1) |i| {
            if (size(T, w, i) < size(T, w, i + 1)) {
                sorted = false;
                swap(T, w, i, i + 1);
            }
        }
    }
}

/// A shift split from its conjugate rotated back next to it, from the end,
/// as faer's (its complex form tests the imaginary parts too).
fn pairConjugates(comptime T: type, w: Values(T)) void {
    var i = len(T, w);
    while (i >= 3) {
        i -= 1;
        if (imag(T, w, i) != -imag(T, w, i - 1)) {
            // `(i - 2, i - 1, i)` to `(i, i - 2, i - 1)`
            swap(T, w, i, i - 1);
            swap(T, w, i - 1, i - 2);
        }
        if (i < 2) break;
        i -= 1;
    }
}
