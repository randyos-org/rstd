//! The SVD's secular equation, Reference-LAPACK's `xLASD4` and `xLASD5`
//! (`lapack-netlib/SRC/dlasd4.f`, `dlasd5.f`, OpenBLAS v0.3.34; modified
//! BSD), with `laed4.zig`'s `laed6`: `bidiag_svd.zig`'s root solver (issue
//! #1356). The `s` and `d` routines are the same; indices are 0-based.

const std = @import("std");
const laed4 = @import("laed4.zig");

/// `MAXIT` (`dlasd4.f`).
const maxit = 400;

/// A root `σ = shift + tau`, `shift` the pole `dlasd4.f` takes as its
/// origin (0 for `n` 1), so `d(j) - σ` is `(d(j) - shift) - tau` to full
/// accuracy.
pub fn Root(comptime F: type) type {
    return struct { shift: F, tau: F };
}

/// `DLASD4`: the `i`-th root `σ` of `1 + rho Σ z(j)² / ((d(j) - σ) (d(j) +
/// σ))`, `0 <= d` strictly increasing, `rho > 0`, `‖z‖ = 1`; `delta(j) =
/// d(j) - σ` and `work(j) = d(j) + σ` (`n` 1: both 1). `NoConvergence`
/// after `MAXIT` iterations (`INFO = 1`).
pub fn lasd4(comptime F: type, i: usize, d: []const F, z: []const F, delta: []F, work: []F, rho: F) error{NoConvergence}!Root(F) {
    const n = d.len;
    if (n == 1) {
        delta[0] = 1;
        work[0] = 1;
        return .{ .shift = 0, .tau = @sqrt(d[0] * d[0] + rho * z[0] * z[0]) };
    }
    if (n == 2) return lasd5(F, i, d[0..2].*, z[0..2].*, delta[0..2], work[0..2], rho);
    if (i == n - 1) return lastRoot(F, d, z, delta, work, rho);
    return innerRoot(F, i, d, z, delta, work, rho);
}

/// `ψ` over `j < ii`, `φ` over `j > ii` (descending), their derivatives,
/// and the error bound's partial sum (`dlasd4.f` loops 150 and 160).
fn Sums(comptime F: type) type {
    return struct {
        psi: F = 0,
        dpsi: F = 0,
        phi: F = 0,
        dphi: F = 0,
        erretm: F = 0,

        fn of(z: []const F, delta: []const F, work: []const F, ii: usize) @This() {
            var s: @This() = .{};
            for (0..ii) |j| {
                const t = z[j] / (work[j] * delta[j]);
                s.psi += z[j] * t;
                s.dpsi += t * t;
                s.erretm += s.psi;
            }
            s.erretm = @abs(s.erretm);
            var j = z.len;
            while (j > ii + 1) {
                j -= 1;
                const t = z[j] / (work[j] * delta[j]);
                s.phi += z[j] * t;
                s.dphi += t * t;
                s.erretm += s.phi;
            }
            return s;
        }
    };
}

/// `σ` moves by `eta`: `delta` down, `work` up.
fn step(comptime F: type, delta: []F, work: []F, eta: F) void {
    for (work, delta) |*w, *dl| {
        w.* += eta;
        dl.* -= eta;
    }
}

/// `I = N` (`dlasd4.f`, the first branch): origin `d(n - 1)`.
fn lastRoot(comptime F: type, d: []const F, z: []const F, delta: []F, work: []F, rho: F) error{NoConvergence}!Root(F) {
    const n = d.len;
    const eps = std.math.floatEps(F) / 2; // `DLAMCH('Epsilon')`
    const rhoinv = 1 / rho;
    const dn = d[n - 1];
    const dm = d[n - 2];
    const half = rho / 2;
    const t1 = half / (dn + @sqrt(dn * dn + half));
    for (work, delta, d) |*w, *dl, dj| {
        w.* = dj + dn + t1;
        dl.* = (dj - dn) - t1;
    }
    var psi: F = 0;
    for (0..n - 2) |j| psi += z[j] * z[j] / (delta[j] * work[j]);
    const c = rhoinv + psi;
    const w0 = c + z[n - 2] * z[n - 2] / (delta[n - 2] * work[n - 2]) + z[n - 1] * z[n - 1] / (delta[n - 1] * work[n - 1]);
    // w0 <= 0: the root lies in (d(n), d(n) + rho / 2]; at its end if the
    // two-pole model is still too small there
    const at_end = w0 <= 0 and blk: {
        const r = @sqrt(dn * dn + rho);
        break :blk c <= z[n - 2] * z[n - 2] / ((dm + r) * (dn - dm + rho / (dn + r))) + z[n - 1] * z[n - 1] / rho;
    };
    var tau: F = if (at_end) rho else lastGuess(F, d, z, c);
    var sigma = dn + tau;
    for (work, delta, d) |*w, *dl, dj| {
        w.* = dj + dn + tau;
        dl.* = (dj - dn) - tau;
    }
    var s = Sums(F).of(z, delta, work, n - 1);
    var t = z[n - 1] / (delta[n - 1] * work[n - 1]);
    var phi = z[n - 1] * t;
    var dphi = t * t;
    var erretm = 8 * (-phi - s.psi) + s.erretm - phi + rhoinv;
    var w = rhoinv + phi + s.psi;
    for (2..maxit + 1) |niter| {
        if (@abs(w) <= eps * erretm) return .{ .shift = dn, .tau = tau };
        const first = niter == 2;
        const dtnsq1 = work[n - 2] * delta[n - 2];
        const dtnsq = work[n - 1] * delta[n - 1];
        var cc = w - dtnsq1 * s.dpsi - dtnsq * dphi;
        const a = (dtnsq + dtnsq1) * w - dtnsq * dtnsq1 * (s.dpsi + dphi);
        const b = dtnsq * dtnsq1 * w;
        if (first and cc < 0) cc = @abs(cc);
        var eta = if (first and cc == 0)
            rho - sigma * sigma
        else if (a >= 0)
            (a + @sqrt(@abs(a * a - 4 * b * cc))) / (2 * cc)
        else
            2 * b / (a - @sqrt(@abs(a * a - 4 * b * cc)));
        // a step of the wrong sign: Newton's instead
        if (w * eta > 0) eta = -w / (s.dpsi + dphi);
        const temp = eta - dtnsq;
        if (first) {
            if (temp > rho) eta = rho + dtnsq;
        } else if (temp <= 0) eta /= 2;
        eta = eta / (sigma + @sqrt(eta + sigma * sigma));
        tau += eta;
        sigma += eta;
        step(F, delta, work, eta);
        s = Sums(F).of(z, delta, work, n - 1);
        t = z[n - 1] / (work[n - 1] * delta[n - 1]);
        phi = z[n - 1] * t;
        dphi = t * t;
        erretm = 8 * (-phi - s.psi) + s.erretm - phi + rhoinv;
        w = rhoinv + phi + s.psi;
    }
    return error.NoConvergence;
}

/// `dlasd4.f`'s initial `TAU` for `I = N` from the last two poles.
fn lastGuess(comptime F: type, d: []const F, z: []const F, c: F) F {
    const n = d.len;
    const dn = d[n - 1];
    const delsq = (dn - d[n - 2]) * (dn + d[n - 2]);
    const a = -c * delsq + z[n - 2] * z[n - 2] + z[n - 1] * z[n - 1];
    const b = z[n - 1] * z[n - 1] * delsq;
    const tau2 = if (a < 0) 2 * b / (@sqrt(a * a + 4 * b * c) - a) else (a + @sqrt(a * a + 4 * b * c)) / (2 * c);
    return tau2 / (dn + @sqrt(dn * dn + tau2));
}

/// `I < N` (`dlasd4.f`, the second branch): origin `d(i)` or `d(i + 1)`,
/// whichever is nearer.
fn innerRoot(comptime F: type, i: usize, d: []const F, z: []const F, delta: []F, work: []F, rho: F) error{NoConvergence}!Root(F) {
    const n = d.len;
    const eps = std.math.floatEps(F) / 2; // `DLAMCH('Epsilon')`
    const rhoinv = 1 / rho;
    const ip1 = i + 1;
    const delsq = (d[ip1] - d[i]) * (d[ip1] + d[i]);
    const delsq2 = delsq / 2;
    const sq2 = @sqrt((d[i] * d[i] + d[ip1] * d[ip1]) / 2);
    const mid = delsq2 / (d[i] + sq2);
    for (work, delta, d) |*w, *dl, dj| {
        w.* = dj + d[i] + mid;
        dl.* = (dj - d[i]) - mid;
    }
    var psi: F = 0;
    for (0..i) |j| psi += z[j] * z[j] / (work[j] * delta[j]);
    var phi: F = 0;
    var jj = n;
    while (jj > i + 2) {
        jj -= 1;
        phi += z[jj] * z[jj] / (work[jj] * delta[jj]);
    }
    const c = rhoinv + psi + phi;
    const w0 = c + z[i] * z[i] / (work[i] * delta[i]) + z[ip1] * z[ip1] / (work[ip1] * delta[ip1]);
    // w0 > 0: d(i) < the root < the midpoint, origin d(i)
    const orgati = w0 > 0;
    var geomavg = false;
    var sglb: F = undefined;
    var sgub: F = undefined;
    var tau: F = undefined;
    if (orgati) {
        sglb = 0;
        sgub = delsq2 / (d[i] + sq2);
        const a = c * delsq + z[i] * z[i] + z[ip1] * z[ip1];
        const b = z[i] * z[i] * delsq;
        const tau2 = if (a > 0) 2 * b / (a + @sqrt(@abs(a * a - 4 * b * c))) else (a - @sqrt(@abs(a * a - 4 * b * c))) / (2 * c);
        tau = tau2 / (d[i] + @sqrt(d[i] * d[i] + tau2));
        // a tiny d(i) and z(i): the root is near d(i), bisect geometrically
        const t = @sqrt(eps);
        if (d[i] <= t * d[ip1] and @abs(z[i]) <= t and d[i] > 0) {
            tau = @min(10 * d[i], sgub);
            geomavg = true;
        }
    } else {
        sglb = -delsq2 / (d[ip1] + sq2);
        sgub = 0;
        const a = c * delsq - z[i] * z[i] - z[ip1] * z[ip1];
        const b = z[ip1] * z[ip1] * delsq;
        const tau2 = if (a < 0) 2 * b / (a - @sqrt(@abs(a * a + 4 * b * c))) else -(a + @sqrt(@abs(a * a + 4 * b * c))) / (2 * c);
        tau = tau2 / (d[ip1] + @sqrt(@abs(d[ip1] * d[ip1] + tau2)));
    }
    const ii = if (orgati) i else ip1;
    const org = d[ii];
    var sigma = org + tau;
    for (work, delta, d) |*w, *dl, dj| {
        w.* = dj + org + tau;
        dl.* = (dj - org) - tau;
    }
    var s = Sums(F).of(z, delta, work, ii);
    var w = rhoinv + s.phi + s.psi;
    // w is the function without its ii-th term
    var swtch3 = ii != 0 and ii != n - 1 and (if (orgati) w < 0 else w > 0);
    var temp = z[ii] / (work[ii] * delta[ii]);
    var dw = s.dpsi + s.dphi + temp * temp;
    temp = z[ii] * temp;
    w += temp;
    var erretm = 8 * (s.phi - s.psi) + s.erretm + 2 * rhoinv + 3 * @abs(temp);
    var swtch = false;
    for (2..maxit + 1) |niter| {
        if (@abs(w) <= eps * erretm) return .{ .shift = org, .tau = tau };
        if (w <= 0) sglb = @max(sglb, tau) else sgub = @min(sgub, tau);
        var eta: F = undefined;
        if (swtch3) {
            // interpolation by the three nearest poles; two if it fails
            const dtiim = work[ii - 1] * delta[ii - 1];
            const dtiip = work[ii + 1] * delta[ii + 1];
            const cz = threePole(F, rhoinv, s, d, z, dtiim, dtiip, ii, orgati, swtch);
            if (laed4.laed6(F, niter == 2, orgati, cz.c, .{ dtiim, delta[ii] * work[ii], dtiip }, cz.zz, w)) |e| {
                eta = e;
            } else |_| {
                swtch3 = false;
                eta = twoPole(F, &s, z, delta, work, i, ii, delsq, w, dw, orgati, swtch);
            }
        } else eta = twoPole(F, &s, z, delta, work, i, ii, delsq, w, dw, orgati, swtch);
        if (w * eta >= 0) eta = -w / dw;
        eta = eta / (sigma + @sqrt(sigma * sigma + eta));
        if (tau + eta > sgub or tau + eta < sglb) {
            eta = if (w < 0) (sgub - tau) / 2 else (sglb - tau) / 2;
            if (geomavg) {
                if (w < 0) {
                    if (tau > 0) eta = @sqrt(sgub * tau) - tau;
                } else if (sglb > 0) eta = @sqrt(sglb * tau) - tau;
            }
        }
        const prew = w;
        tau += eta;
        sigma += eta;
        step(F, delta, work, eta);
        s = Sums(F).of(z, delta, work, ii);
        temp = z[ii] / (work[ii] * delta[ii]);
        dw = s.dpsi + s.dphi + temp * temp;
        temp = z[ii] * temp;
        w = rhoinv + s.phi + s.psi + temp;
        erretm = 8 * (s.phi - s.psi) + s.erretm + 2 * rhoinv + 3 * @abs(temp);
        if (niter == 2) {
            swtch = if (orgati) -w > @abs(prew) / 10 else w > @abs(prew) / 10;
        } else if (w * prew > 0 and @abs(w) > @abs(prew) / 10) swtch = !swtch;
    }
    return error.NoConvergence;
}

fn sq(comptime F: type, x: F) F {
    return x * x;
}

/// `dlasd4.f`'s step from the two poles `d(i)` and `d(i + 1)`; with
/// `swtch`, `ψ'` or `φ'` takes the `ii`-th term.
fn twoPole(comptime F: type, s: *Sums(F), z: []const F, delta: []const F, work: []const F, i: usize, ii: usize, delsq: F, w: F, dw: F, orgati: bool, swtch: bool) F {
    const ip1 = i + 1;
    const dtipsq = work[ip1] * delta[ip1];
    const dtisq = work[i] * delta[i];
    var c: F = undefined;
    if (!swtch) {
        c = if (orgati) w - dtipsq * dw + delsq * sq(F, z[i] / dtisq) else w - dtisq * dw - delsq * sq(F, z[ip1] / dtipsq);
    } else {
        const t = z[ii] / (work[ii] * delta[ii]);
        if (orgati) s.dpsi += t * t else s.dphi += t * t;
        c = w - dtisq * s.dpsi - dtipsq * s.dphi;
    }
    var a = (dtipsq + dtisq) * w - dtipsq * dtisq * dw;
    const b = dtipsq * dtisq * w;
    if (c == 0) {
        if (a == 0) a = if (swtch)
            dtisq * dtisq * s.dpsi + dtipsq * dtipsq * s.dphi
        else if (orgati)
            z[i] * z[i] + dtipsq * dtipsq * (s.dpsi + s.dphi)
        else
            z[ip1] * z[ip1] + dtisq * dtisq * (s.dpsi + s.dphi);
        return b / a;
    }
    return if (a <= 0) (a - @sqrt(@abs(a * a - 4 * b * c))) / (2 * c) else 2 * b / (a + @sqrt(@abs(a * a - 4 * b * c)));
}

/// The three-pole interpolation's `C` (`DLAED6`'s `RHO`) and `ZZ`,
/// `dlasd4.f`.
fn threePole(comptime F: type, rhoinv: F, s: Sums(F), d: []const F, z: []const F, dtiim: F, dtiip: F, ii: usize, orgati: bool, swtch: bool) struct { c: F, zz: [3]F } {
    const temp = rhoinv + s.psi + s.phi;
    const mid = z[ii] * z[ii];
    if (swtch) return .{ .c = temp - dtiim * s.dpsi - dtiip * s.dphi, .zz = .{ dtiim * dtiim * s.dpsi, mid, dtiip * dtiip * s.dphi } };
    const lo = d[ii - 1];
    const hi = d[ii + 1];
    if (orgati) {
        const t1 = sq(F, z[ii - 1] / dtiim);
        return .{
            .c = temp - dtiip * (s.dpsi + s.dphi) - (lo - hi) * (lo + hi) * t1,
            .zz = .{ z[ii - 1] * z[ii - 1], mid, if (s.dpsi < t1) dtiip * dtiip * s.dphi else dtiip * dtiip * ((s.dpsi - t1) + s.dphi) },
        };
    }
    const t1 = sq(F, z[ii + 1] / dtiip);
    return .{
        .c = temp - dtiim * (s.dpsi + s.dphi) - (hi - lo) * (lo + hi) * t1,
        .zz = .{ if (s.dphi < t1) dtiim * dtiim * s.dpsi else dtiim * dtiim * (s.dpsi + (s.dphi - t1)), mid, z[ii + 1] * z[ii + 1] },
    };
}

/// `DLASD5`: the `i`-th (0 or 1) root of the 2 x 2 secular equation.
pub fn lasd5(comptime F: type, i: usize, d: [2]F, z: [2]F, delta: *[2]F, work: *[2]F, rho: F) Root(F) {
    const del = d[1] - d[0];
    const delsq = del * (d[1] + d[0]);
    const zsq = rho * (z[0] * z[0] + z[1] * z[1]);
    if (i == 0) {
        const w = 1 + 4 * rho * (z[1] * z[1] / (d[0] + 3 * d[1]) - z[0] * z[0] / (3 * d[0] + d[1])) / del;
        if (w > 0) {
            // d(0) < the root < the midpoint
            const b = delsq + zsq;
            const c = rho * z[0] * z[0] * delsq;
            var tau = 2 * c / (b + @sqrt(@abs(b * b - 4 * c)));
            tau = tau / (d[0] + @sqrt(d[0] * d[0] + tau));
            delta.* = .{ -tau, del - tau };
            work.* = .{ 2 * d[0] + tau, (d[0] + tau) + d[1] };
            return .{ .shift = d[0], .tau = tau };
        }
        const b = -delsq + zsq;
        const c = rho * z[1] * z[1] * delsq;
        var tau = if (b > 0) -2 * c / (b + @sqrt(b * b + 4 * c)) else (b - @sqrt(b * b + 4 * c)) / 2;
        tau = tau / (d[1] + @sqrt(@abs(d[1] * d[1] + tau)));
        delta.* = .{ -(del + tau), -tau };
        work.* = .{ d[0] + tau + d[1], 2 * d[1] + tau };
        return .{ .shift = d[1], .tau = tau };
    }
    const b = -delsq + zsq;
    const c = rho * z[1] * z[1] * delsq;
    var tau = if (b > 0) (b + @sqrt(b * b + 4 * c)) / 2 else 2 * c / (-b + @sqrt(b * b + 4 * c));
    tau = tau / (d[1] + @sqrt(d[1] * d[1] + tau));
    delta.* = .{ -(del + tau), -tau };
    work.* = .{ d[0] + tau + d[1], 2 * d[1] + tau };
    return .{ .shift = d[1], .tau = tau };
}
