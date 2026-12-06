//! `xSTERF`: the symmetric tridiagonal's eigenvalues by the Pal-Walker-Kahan
//! root-free QL or QR iteration, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dsterf.f`, OpenBLAS v0.3.34-794-gdbf2c24c9; modified
//! BSD). The `s` and `d` routines are the same; indices are 0-based. Also
//! `xLANST('M')`, which `stebr.zig` shares.

const std = @import("std");
const sysinfo = @import("builtin");
const ops = @import("ops.zig");
const auxiliary = @import("auxiliary.zig");
const laev2 = @import("laev2.zig");

const Mat = ops.Mat;

/// `MAXIT`: the iterations allowed per eigenvalue.
const maxit = 30;

/// `DSTERF`: the eigenvalues of the symmetric tridiagonal with diagonal `d`
/// and off-diagonal `e` (`d.len - 1`) into `d`, increasing; `e` is
/// destroyed. `NoConvergence` after `30 n` iterations in all (the
/// reference's `INFO > 0`), `d` then unsorted.
pub fn sterf(comptime F: type, d: []F, e: []F) error{NoConvergence}!void {
    const n = d.len;
    if (n <= 1) return;
    std.debug.assert(e.len == n - 1);
    const eps = std.math.floatEps(F) / 2; // `DLAMCH('E')`
    const eps2 = eps * eps;
    const safmin = std.math.floatMin(F);
    const safmax = 1 / safmin;
    const ssfmax = @sqrt(safmax) / 3;
    const ssfmin = @sqrt(safmin) / eps2;
    const nmaxit = n * maxit;
    var jtot: usize = 0;
    var l1: usize = 0;
    // `10`: the next unreduced block
    while (l1 < n) {
        if (l1 > 0) e[l1 - 1] = 0;
        var m = l1;
        while (m < n - 1) : (m += 1) {
            if (@abs(e[m]) <= (@sqrt(@abs(d[m])) * @sqrt(@abs(d[m + 1]))) * eps) {
                e[m] = 0;
                break;
            }
        }
        const lsv = l1;
        const lendsv = m;
        l1 = m + 1;
        if (lendsv == lsv) continue;
        const anorm = lanst(F, d[lsv .. lendsv + 1], e[lsv..lendsv]);
        if (anorm == 0) continue;
        const scale: ?F = if (anorm > ssfmax) ssfmax else if (anorm < ssfmin) ssfmin else null;
        if (scale) |to| {
            auxiliary.lascl(F, false, anorm, to, column(F, d[lsv .. lendsv + 1]));
            auxiliary.lascl(F, false, anorm, to, column(F, e[lsv..lendsv]));
        }
        for (e[lsv..lendsv]) |*x| x.* *= x.*;
        // QL when the block's last diagonal is the larger, else QR
        if (@abs(d[lendsv]) < @abs(d[lsv])) {
            reduceQr(F, d, e, lendsv, lsv, eps2, &jtot, nmaxit);
        } else reduceQl(F, d, e, lsv, lendsv, eps2, &jtot, nmaxit);
        // `150`
        if (scale) |to| auxiliary.lascl(F, false, to, anorm, column(F, d[lsv .. lendsv + 1]));
        if (jtot >= nmaxit) {
            for (e) |x| if (x != 0) return error.NoConvergence;
            // the reference returns unsorted here; sorted, as promised
            break;
        }
    }
    auxiliary.lasrt(F, .increasing, d);
}

/// `50` to `90`: the QL iteration on `l..lend` (`l <= lend`), `e` squared.
fn reduceQl(comptime F: type, d: []F, e: []F, l_start: usize, lend: usize, eps2: F, jtot: *usize, nmaxit: usize) void {
    var l = l_start;
    while (l <= lend) {
        var m = l;
        while (m < lend) : (m += 1) {
            if (@abs(e[m]) <= eps2 * @abs(d[m] * d[m + 1])) break;
        }
        if (m < lend) e[m] = 0;
        const p0 = d[l];
        if (m == l) {
            // `90`
            d[l] = p0;
            l += 1;
            continue;
        }
        if (m == l + 1) {
            const r = laev2.lae2(F, d[l], @sqrt(e[l]), d[l + 1]);
            d[l] = r.rt1;
            d[l + 1] = r.rt2;
            e[l] = 0;
            l += 2;
            continue;
        }
        if (jtot.* == nmaxit) return;
        jtot.* += 1;
        const rte = @sqrt(e[l]);
        var sigma = (d[l + 1] - p0) / (2 * rte);
        const r0 = auxiliary.lapy2(F, sigma, 1);
        sigma = p0 - (rte / (sigma + std.math.copysign(r0, sigma)));
        var c: F = 1;
        var s: F = 0;
        var gamma = d[m] - sigma;
        var p = gamma * gamma;
        var i = m;
        while (i > l) {
            i -= 1;
            const bb = e[i];
            const r = p + bb;
            if (i != m - 1) e[i + 1] = s * r;
            const oldc = c;
            c = p / r;
            s = unpaired(F, bb / r);
            const oldgam = gamma;
            const alpha = d[i];
            gamma = c * (alpha - sigma) - s * oldgam;
            d[i + 1] = oldgam + (alpha - gamma);
            p = if (c != 0) (gamma * gamma) / c else oldc * bb;
        }
        e[l] = s * p;
        d[l] = sigma + gamma;
    }
}

/// `100` to `140`: the QR iteration on `lend..l` (`l >= lend`), `e` squared.
fn reduceQr(comptime F: type, d: []F, e: []F, l_start: usize, lend: usize, eps2: F, jtot: *usize, nmaxit: usize) void {
    // `l` may step below `lend` (to -1): signed
    var l: isize = @intCast(l_start);
    const le: isize = @intCast(lend);
    while (l >= le) {
        const lu: usize = @intCast(l);
        var m = lu;
        while (m > lend) : (m -= 1) {
            if (@abs(e[m - 1]) <= eps2 * @abs(d[m] * d[m - 1])) break;
        }
        if (m > lend) e[m - 1] = 0;
        const p0 = d[lu];
        if (m == lu) {
            // `140`
            d[lu] = p0;
            l -= 1;
            continue;
        }
        if (m + 1 == lu) {
            const r = laev2.lae2(F, d[lu], @sqrt(e[lu - 1]), d[lu - 1]);
            d[lu] = r.rt1;
            d[lu - 1] = r.rt2;
            e[lu - 1] = 0;
            l -= 2;
            continue;
        }
        if (jtot.* == nmaxit) return;
        jtot.* += 1;
        const rte = @sqrt(e[lu - 1]);
        var sigma = (d[lu - 1] - p0) / (2 * rte);
        const r0 = auxiliary.lapy2(F, sigma, 1);
        sigma = p0 - (rte / (sigma + std.math.copysign(r0, sigma)));
        var c: F = 1;
        var s: F = 0;
        var gamma = d[m] - sigma;
        var p = gamma * gamma;
        for (m..lu) |i| {
            const bb = e[i];
            const r = p + bb;
            if (i != m) e[i - 1] = s * r;
            const oldc = c;
            c = p / r;
            s = unpaired(F, bb / r);
            const oldgam = gamma;
            const alpha = d[i + 1];
            gamma = c * (alpha - sigma) - s * oldgam;
            d[i] = oldgam + (alpha - gamma);
            p = if (c != 0) (gamma * gamma) / c else oldc * bb;
        }
        e[lu - 1] = s * p;
        d[lu] = sigma + gamma;
    }
}

/// `xLANST('M')`: the largest `|d(i)|`, `|e(i)|`, NaN if any is NaN.
pub fn lanst(comptime F: type, d: []const F, e: []const F) F {
    const a = auxiliary.normMax(F, column(F, @constCast(d)));
    if (std.math.isNan(a) or e.len == 0) return a;
    const b = auxiliary.normMax(F, column(F, @constCast(e)));
    return if (std.math.isNan(b)) b else @max(a, b);
}

/// `x` as a one-column matrix, for `auxiliary`'s routines.
pub fn column(comptime F: type, x: []F) Mat(F) {
    return .{ .ptr = x.ptr, .rows = x.len, .cols = 1, .ld = @max(x.len, 1) };
}

/// `x` through an empty `asm`, so LLVM's SLP vectorizer cannot pack `s = bb / r`
/// with `c = p / r`: packed, the shuffles and the blend lengthened the
/// division chain, and `sterf` ran 1.07 to 1.10 times `dsterf_`'s time; kept
/// apart, 0.85 to 0.95 times the packed time, same bits (Zen 3, issue #1385).
fn unpaired(comptime F: type, x: F) F {
    const sse = sysinfo.target.cpu.arch == .x86_64 and sysinfo.target.cpu.has(.x86, .sse2);
    if (!sse or (F != f32 and F != f64)) return x;
    return asm (""
        : [y] "=x" (-> F),
        : [x] "0" (x),
    );
}
