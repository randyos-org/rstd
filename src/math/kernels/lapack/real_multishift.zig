//! The real multishift QR from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/evd/schur/real_schur.rs`'s `multishift_qr` (LAPACK's
//! `xLAQR0`) with `schur/mod.rs`'s `SchurParams` defaults: each pass an
//! aggressive early deflation of the active block's trailing window
//! (`schur_deflate.zig`), then, unless it deflated enough, a sweep of the
//! undeflated eigenvalues as shifts (`schur_sweep.zig`); `lahqr` below
//! `blocking_threshold`.

const std = @import("std");
const ops = @import("ops.zig");
const real_schur = @import("real_schur.zig");
const schur_sweep = @import("schur_sweep.zig");
const schur_deflate = @import("schur_deflate.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Error = ops.Error;

/// `SchurParams::auto`'s `blocking_threshold`: `lahqr` below it.
pub const blocking_threshold = 75;

/// Where `geev` and `gees` take it: from 250, where it passed `lahqr` on the
/// Intel Mac (f64 0.62 times `lahqr`'s speed at 200, 1.13 at 250, 2.1 at
/// 400; f32 0.88, 1.58, 2.75; #927). Faer's 75 is `blocking_threshold`.
pub const route_from = 250;

/// `nibble_threshold`: the percent of the deflation window that, deflated,
/// skips the sweep.
const nibble_threshold = 50;

/// `default_recommended_shift_count`.
fn shiftCount(n: usize) usize {
    if (n < 30) return 2;
    if (n < 60) return 4;
    if (n < 150) return 12;
    if (n < 590) return 32;
    if (n < 3000) return 64;
    if (n < 6000) return 128;
    return 256;
}

/// `default_recommended_deflation_window`.
fn deflationWindow(n: usize) usize {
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

/// `multishift_qr`: as `real_schur.lahqr` (the same arguments and result:
/// 0, or `INFO` when the iterations run out), by multishift sweeps from
/// `blocking_threshold`. `a`'s strictly lower part past the subdiagonal is
/// workspace: unspecified after.
pub fn multishift(al: Allocator, io: Io, comptime F: type, want_t: bool, a: Mat(F), z: ?Mat(F), w_re: []F, w_im: []F, ilo: usize, ihi: usize) Error!usize {
    const n = a.rows;
    const nh = ihi - ilo;
    const non_convergence_limit_window = 5;
    const non_convergence_limit_shift = 6;
    const dat1: F = 0.75;
    const dat2: F = -0.4375;
    const nmin = @max(15, blocking_threshold);
    if (n < nmin) return real_schur.lahqr(io, F, want_t, a, z, w_re, w_im, ilo, ihi);
    if (nh == 0) return 0;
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
            if (ilo + 1 == istop) {
                w_re[ilo] = a.get(ilo, ilo);
                w_im[ilo] = 0;
            }
            break;
        }
        var istart = ilo;
        var i = istop - 1;
        while (i > ilo) : (i -= 1) {
            if (a.get(i, i - 1) == 0) {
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
            if (kwtop > istart + 2 and @abs(a.get(kwtop, kwtop - 1)) > @abs(a.get(kwtop - 1, kwtop - 2))) nw += 1;
        }
        const d = try schur_deflate.deflate(al, io, F, want_t, a, z, .{ .re = w_re, .im = w_im }, istart, istop, nw);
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
                    const ss = @abs(a.get(k, k - 1)) + @abs(a.get(k - 1, k - 2));
                    const aa = dat1 * ss + a.get(k, k);
                    const e = real_schur.eig22(F, aa, ss, dat2 * ss, aa);
                    w_re[k - 1] = e[0][0];
                    w_im[k - 1] = e[0][1];
                    w_re[k] = e[1][0];
                    w_im[k] = e[1][1];
                } else {
                    w_re[k] = a.get(k, k);
                    w_re[k - 1] = a.get(k, k);
                    w_im[k] = 0;
                    w_im[k - 1] = 0;
                }
                if (k < 2) break;
            }
        } else {
            if (d.ns <= ns / 2) {
                // too few shifts left: the trailing `ns` square's eigenvalues, copied
                // to the workspace first as `dlaqr0.f` does (faer's reads it as it lies)
                const temp = a.sub(n - ns, 0, ns, ns);
                temp.copyFrom(a.sub(istop - ns, istop - ns, ns, ns));
                const ierr = real_schur.lahqr(io, F, false, temp, null, w_re[istop - ns .. istop], w_im[istop - ns .. istop], 0, ns);
                ns -= ierr;
                if (ns < 2) {
                    const e = real_schur.eig22(F, a.get(istop - 2, istop - 2), a.get(istop - 2, istop - 1), a.get(istop - 1, istop - 2), a.get(istop - 1, istop - 1));
                    w_re[istop - 2] = e[0][0];
                    w_im[istop - 2] = e[0][1];
                    w_re[istop - 1] = e[1][0];
                    w_im[istop - 1] = e[1][1];
                    ns = 2;
                }
                i_shifts = istop - ns;
            }
            sortByModulus(F, w_re[i_shifts..istop], w_im[i_shifts..istop]);
            pairConjugates(F, w_re[i_shifts..istop], w_im[i_shifts..istop]);
            if (ns > 1 and ns % 2 == 1) ns -= 1;
            i_shifts = istop - ns;
        }
        if (ns == 2 and w_im[i_shifts] == 0) {
            // two real shifts: the one nearer `a(istop - 1, istop - 1)` twice
            const last = a.get(istop - 1, istop - 1);
            if (@abs(w_re[i_shifts] - last) < @abs(w_re[i_shifts + 1] - last)) {
                w_re[i_shifts + 1] = w_re[i_shifts];
                w_im[i_shifts + 1] = w_im[i_shifts];
            } else {
                w_re[i_shifts] = w_re[i_shifts + 1];
                w_im[i_shifts] = w_im[i_shifts + 1];
            }
        }
        try schur_sweep.sweep(al, io, F, want_t, a, z, .{ .re = w_re[i_shifts .. i_shifts + ns], .im = w_im[i_shifts .. i_shifts + ns] }, istart, istop);
    }
    return 0;
}

/// Faer's bubble sort of the shifts by `|re| + |im|`, largest first.
fn sortByModulus(comptime F: type, re: []F, im: []F) void {
    var sorted = false;
    var k = re.len;
    while (!sorted and k > 0) : (k -= 1) {
        sorted = true;
        for (0..k -| 1) |i| {
            if (@abs(re[i]) + @abs(im[i]) < @abs(re[i + 1]) + @abs(im[i + 1])) {
                sorted = false;
                std.mem.swap(F, &re[i], &re[i + 1]);
                std.mem.swap(F, &im[i], &im[i + 1]);
            }
        }
    }
}

/// A complex shift split from its conjugate rotated back next to it, from
/// the end, as faer's.
fn pairConjugates(comptime F: type, re: []F, im: []F) void {
    var i = re.len;
    while (i >= 3) {
        i -= 1;
        if (im[i] != -im[i - 1]) {
            const r = re[i];
            const m = im[i];
            re[i] = re[i - 1];
            im[i] = im[i - 1];
            re[i - 1] = re[i - 2];
            im[i - 1] = im[i - 2];
            re[i - 2] = r;
            im[i - 2] = m;
        }
        if (i < 2) break;
        i -= 1;
    }
}
