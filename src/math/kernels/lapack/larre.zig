//! `xLARRE`: MRRR's root representations and their eigenvalues,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarre.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), for `stemr` (#1019): per block of
//! `T`, `L D Lᵀ = T - σ I` definite enough, and its eigenvalues by dqds
//! (`lasq.zig`) or by bisection (`larrd`, refined by `larrb`). Indices are
//! 0-based. Serial.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const interface = @import("interface.zig");
const splits = @import("larra.zig");
const counts = @import("larrc.zig");
const bisect = @import("larrd.zig");
const one_eigenvalue = @import("larrk.zig");
const refine = @import("larrb.zig");
const lasq = @import("lasq.zig");
const random = @import("laruv.zig");

const Allocator = std.mem.Allocator;
const SpectrumRange = interface.SpectrumRange;

/// `FAC`: a range holding more than this share of a block's eigenvalues
/// takes dqds for all of them.
const fac = 0.5;
/// `MAXGROWTH`: the largest pivot growth of a representation, in units of
/// the block's spectral diameter.
const maxgrowth = 64;
/// `FUDGE`: how far a last-resort shift lies past the Gershgorin bound.
const fudge = 2;
/// `MAXTRY`: the shifts tried per block.
const maxtry = 6;
/// `PERT`: the random relative perturbation of `D` and `L`, in units of `eps`.
const pert = 8;
/// `HNDRD`: the eigenvalue bounds' widening, in units of `eps`.
const hndrd = 100;

/// No block: entries of `iblock` past `count`, as the reference's zero.
pub const none = std.math.maxInt(usize);

/// What `larre` found: `count` eigenvalues of `blocks` blocks, `pivmin`,
/// and the interval `(vl, vu]` searched (the Gershgorin interval for
/// `.all`; `larrd`'s for `.indices`).
pub fn Roots(comptime F: type) type {
    return struct { count: usize, blocks: usize, pivmin: F, vl: F, vu: F };
}

/// What `larre` returns: the range's errors and a slice too short;
/// `BisectionFailed` (`INFO = -1`: `larrd` or `larrk` did not converge or
/// found too few); `NoRepresentation` (`INFO = 2`: no shift gave a
/// representation in `maxtry` tries); `DqdsFailed` (`INFO` -5 and -6: dqds
/// did not converge, or found a negative eigenvalue of a definite
/// representation); the allocator's.
pub const LarreError = error{ EmptyInterval, IndexOutOfRange, BisectionFailed, NoRepresentation, DqdsFailed } || strided.SliceError || Allocator.Error;

/// `DLARRE` (`dlarre.f`): `T` (diagonal `d`, off-diagonal `e` and its
/// squares `e2`, `n - 1` of them, each slice `n` long) split by `larra`
/// at `spltol` into blocks, `isplit[b]` one past block `b`'s last row;
/// then for each block holding eigenvalues `range` selects, its root
/// representation `L D Lᵀ = T - σ I` (randomly perturbed by `8 eps` where
/// it holds several, as the reference) overwriting `d` (`D`) and `e` (`L`,
/// `σ` at the block's last row), and those eigenvalues of it in `w`
/// within `werr`, by block, `wgap[k]` the gap to the next, `iblock[k]` the
/// block and `indexw[k]` the index within it. dqds takes every eigenvalue
/// of a block where `range` is `.all` or holds more than `fac` of them;
/// else `larrd`'s bisection to `sqrt(eps)`, refined by `larrb` to `rtol1`
/// relative to the gap and `rtol2` to the eigenvalue. `gers` (`2 n`)
/// returns the Gershgorin intervals; `w`, `werr`, `wgap`, `iblock`,
/// `indexw` and `isplit` hold `n`.
pub fn larre(allocator: Allocator, comptime F: type, range: SpectrumRange(F), d: []F, e: []F, e2: []F, rtol1: F, rtol2: F, spltol: F, isplit: []usize, w: []F, werr: []F, wgap: []F, iblock: []usize, indexw: []usize, gers: []F) LarreError!Roots(F) {
    const n = d.len;
    switch (range) {
        .all => {},
        .values => |v| if (!(v.lo < v.hi)) return error.EmptyInterval,
        .indices => |ix| if (n > 0 and !(ix.first <= ix.last and ix.last < n)) return error.IndexOutOfRange,
    }
    if (n == 0) return .{ .count = 0, .blocks = 0, .pivmin = 0, .vl = 0, .vu = 0 };
    if (e.len < n or e2.len < n or isplit.len < n or w.len < n or werr.len < n or wgap.len < n or iblock.len < n or indexw.len < n or gers.len < 2 * n) return error.SliceTooShort;
    var sel = range;
    if (sel == .indices and sel.indices.first == 0 and sel.indices.last == n - 1) sel = .all;
    const all = sel == .all;
    const safmin = std.math.floatMin(F);
    const eps = std.math.floatEps(F);
    const rtl = @sqrt(eps);
    const bsrtol = @sqrt(eps);
    var vl: F = if (sel == .values) sel.values.lo else 0;
    var vu: F = if (sel == .values) sel.values.hi else 0;

    if (n == 1) {
        isplit[0] = 1;
        e[0] = 0;
        const found = switch (sel) {
            .all => true,
            .values => d[0] > vl and d[0] <= vu,
            .indices => |ix| ix.first == 0 and ix.last == 0,
        };
        gers[0] = d[0];
        gers[1] = d[0];
        if (!found) return .{ .count = 0, .blocks = 1, .pivmin = safmin, .vl = vl, .vu = vu };
        w[0] = d[0];
        werr[0] = 0;
        wgap[0] = 0;
        iblock[0] = 0;
        indexw[0] = 0;
        return .{ .count = 1, .blocks = 1, .pivmin = safmin, .vl = vl, .vu = vu };
    }

    // Gershgorin intervals, `pivmin`, the splits
    var gl = d[0];
    var gu = d[0];
    var eold: F = 0;
    var emax: F = 0;
    e[n - 1] = 0;
    for (0..n) |i| {
        werr[i] = 0;
        wgap[i] = 0;
        const eabs = @abs(e[i]);
        if (eabs >= emax) emax = eabs;
        const tmp1 = eabs + eold;
        gers[2 * i] = d[i] - tmp1;
        gl = @min(gl, gers[2 * i]);
        gers[2 * i + 1] = d[i] + tmp1;
        gu = @max(gu, gers[2 * i + 1]);
        eold = eabs;
    }
    const pivmin = safmin * @max(1, emax * emax);
    var spdiam = gu - gl;
    const nsplit = splits.larra(F, d, e[0 .. n - 1], e2[0 .. n - 1], spltol, spdiam, isplit);

    // eigenvalues by bisection first, unless dqds takes them all
    var mm: usize = 0;
    if (all) {
        vl = gl;
        vu = gu;
    } else {
        const r = bisect.larrd(allocator, F, sel, .by_block, gers, bsrtol, d, e[0 .. n - 1], e2[0 .. n - 1], pivmin, isplit[0..nsplit], w, werr, iblock, indexw) catch |err| return switch (err) {
            error.EmptyInterval, error.IndexOutOfRange, error.SliceTooShort => unreachable,
            error.IntervalTooSmall, error.Unconverged => error.BisectionFailed,
            error.OutOfMemory => |x| x,
        };
        if (r.incomplete) return error.BisectionFailed;
        mm = r.count;
        vl = r.wl;
        vu = r.wu;
        for (mm..n) |i| {
            w[i] = 0;
            werr[i] = 0;
            iblock[i] = none;
            indexw[i] = 0;
        }
    }

    const fbuf = try allocator.alloc(F, 9 * n);
    defer allocator.free(fbuf);
    const piv = fbuf[0..n];
    const lv = fbuf[n..][0..n];
    const rnd = fbuf[2 * n ..][0 .. 2 * n];
    const lld = fbuf[4 * n ..][0..n];
    const qd = fbuf[5 * n ..][0 .. 4 * n];
    const bwork = try allocator.alloc([2]F, n);
    defer allocator.free(bwork);
    const link = try allocator.alloc(isize, n);
    defer allocator.free(link);

    var m: usize = 0;
    var ibegin: usize = 0;
    var wbegin: usize = 0;
    for (0..nsplit) |jblk| {
        const iend = isplit[jblk] - 1;
        const in = iend - ibegin + 1;
        defer ibegin = iend + 1;
        if (in == 1) {
            const take = switch (sel) {
                .all => true,
                .values => d[ibegin] > vl and d[ibegin] <= vu,
                .indices => wbegin < n and iblock[wbegin] == jblk,
            };
            if (take) {
                w[m] = d[ibegin];
                werr[m] = 0;
                wgap[m] = 0;
                iblock[m] = jblk;
                indexw[m] = 0;
                m += 1;
                wbegin += 1;
            }
            e[iend] = 0;
            continue;
        }
        e[iend] = 0;
        // the block's Gershgorin interval
        gl = d[ibegin];
        gu = d[ibegin];
        for (ibegin..iend + 1) |i| {
            gl = @min(gers[2 * i], gl);
            gu = @max(gers[2 * i + 1], gu);
        }
        spdiam = gu - gl;

        var usedqd = all;
        var mb: usize = 0;
        var wend: usize = 0;
        var indl: usize = 0;
        var indu: usize = 0;
        if (!all) {
            for (wbegin..mm) |i| {
                if (iblock[i] != jblk) break;
                mb += 1;
            }
            if (mb == 0) continue;
            usedqd = @as(F, @floatFromInt(mb)) > fac * @as(F, @floatFromInt(in));
            wend = wbegin + mb - 1;
            for (wbegin..wend) |i| wgap[i] = @max(0, w[i + 1] - werr[i + 1] - (w[i] + werr[i]));
            wgap[wend] = @max(0, vu - (w[wend] + werr[wend]));
            indl = indexw[wbegin];
            indu = indexw[wend];
        }
        var isleft: F = undefined;
        var isrght: F = undefined;
        if (usedqd) {
            // the block's extreme eigenvalues, roughly
            const lo = one_eigenvalue.larrk(F, 0, gl, gu, d[ibegin .. iend + 1], e2[ibegin..iend], pivmin, rtl);
            if (!lo.converged) return error.BisectionFailed;
            isleft = @max(gl, lo.w - lo.werr - hndrd * eps * @abs(lo.w - lo.werr));
            const hi = one_eigenvalue.larrk(F, in - 1, gl, gu, d[ibegin .. iend + 1], e2[ibegin..iend], pivmin, rtl);
            if (!hi.converged) return error.BisectionFailed;
            isrght = @min(gu, hi.w + hi.werr + hndrd * eps * @abs(hi.w + hi.werr));
            spdiam = isrght - isleft;
        } else {
            isleft = @max(gl, w[wbegin] - werr[wbegin] - hndrd * eps * @abs(w[wbegin] - werr[wbegin]));
            isrght = @min(gu, w[wend] + werr[wend] + hndrd * eps * @abs(w[wend] + werr[wend]));
        }
        var s1: F = undefined;
        var s2: F = undefined;
        if (all) {
            indl = 0;
            indu = in - 1;
            mb = in;
            wend = wbegin + mb - 1;
        }
        if (usedqd) {
            s1 = isleft + 0.25 * spdiam;
            s2 = isrght - 0.25 * spdiam;
        } else {
            const tmp = @min(isrght, vu) - @max(isleft, vl);
            s1 = @max(isleft, vl) + 0.25 * tmp;
            s2 = @min(isrght, vu) - 0.25 * tmp;
        }

        // the shift at the end with more eigenvalues near it
        var sigma: F = undefined;
        var sgndef: F = undefined;
        if (mb == 1) {
            sigma = gl;
            sgndef = 1;
        } else {
            const c = counts.larrc(F, .tridiagonal, s1, s2, d[ibegin .. iend + 1], e[ibegin..iend]);
            // the reference's `CNT1 - INDL >= INDU - CNT2`, 1-based
            if (@as(isize, @intCast(c.left)) - @as(isize, @intCast(indl + 1)) >= @as(isize, @intCast(indu + 1)) - @as(isize, @intCast(c.right))) {
                sigma = if (all) @max(isleft, gl) else if (usedqd) isleft else @max(isleft, vl);
                sgndef = 1;
            } else {
                sigma = if (all) @min(isrght, gu) else if (usedqd) isrght else @min(isrght, vu);
                sgndef = -1;
            }
        }
        var tau: F = undefined;
        if (usedqd) {
            tau = spdiam * eps * @as(F, @floatFromInt(n)) + 2 * pivmin;
            tau = @max(tau, 2 * eps * @abs(sigma));
        } else if (mb > 1) {
            const clwdth = w[wend] + werr[wend] - w[wbegin] - werr[wbegin];
            const avgap = @abs(clwdth / @as(F, @floatFromInt(wend - wbegin)));
            if (sgndef == 1) {
                tau = 0.5 * @max(wgap[wbegin], avgap);
                tau = @max(tau, werr[wbegin]);
            } else {
                tau = 0.5 * @max(wgap[wend - 1], avgap);
                tau = @max(tau, werr[wend]);
            }
        } else tau = werr[wbegin];

        // `T - σ I = L D Lᵀ`, until its growth is bounded (and for dqds it is definite)
        const found = for (0..maxtry) |idum| {
            var dpivot = d[ibegin] - sigma;
            piv[0] = dpivot;
            var dmax = @abs(piv[0]);
            for (0..in - 1) |i| {
                const j = ibegin + i;
                const tmp = e[j] * (1 / piv[i]);
                lv[i] = tmp;
                dpivot = (d[j + 1] - sigma) - tmp * e[j];
                piv[i + 1] = dpivot;
                dmax = @max(dmax, @abs(dpivot));
            }
            var norep = dmax > maxgrowth * spdiam;
            if (usedqd and !norep) {
                for (piv[0..in]) |p| if (sgndef * p < 0) {
                    norep = true;
                };
            }
            if (!norep) break true;
            if (idum == maxtry - 2) {
                const nf: F = @floatFromInt(n);
                sigma = if (sgndef == 1) gl - fudge * spdiam * eps * nf - fudge * 2 * pivmin else gu + fudge * spdiam * eps * nf + fudge * 2 * pivmin;
            } else {
                sigma -= sgndef * tau;
                tau *= 2;
            }
        } else false;
        if (!found) return error.NoRepresentation;

        // the representation, perturbed where the block holds several
        e[iend] = sigma;
        @memcpy(d[ibegin .. iend + 1], piv[0..in]);
        @memcpy(e[ibegin..iend], lv[0 .. in - 1]);
        if (mb > 1) {
            var seed = [4]u32{ 1, 1, 1, 1 };
            random.larnvUniform(F, &seed, rnd[0 .. 2 * in - 1]);
            for (0..in - 1) |i| {
                d[ibegin + i] *= 1 + eps * pert * rnd[i];
                e[ibegin + i] *= 1 + eps * pert * rnd[in + i];
            }
            d[iend] *= 1 + eps * 4 * rnd[in - 1];
        }

        if (!usedqd) {
            // bisection's eigenvalues, shifted, refined on the representation
            for (wbegin..wend + 1) |j| {
                w[j] -= sigma;
                werr[j] += @abs(w[j]) * eps;
            }
            for (ibegin..iend) |i| lld[i - ibegin] = d[i] * (e[i] * e[i]);
            refine.larrb(F, d[ibegin .. iend + 1], lld[0 .. in - 1], indl, indu, rtol1, rtol2, indl, w[wbegin..], wgap[wbegin..], werr[wbegin..], bwork, link, pivmin, spdiam, null);
            wgap[wend] = @max(0, (vu - sigma) - (w[wend] + werr[wend]));
            for (indl..indu + 1) |i| {
                iblock[m] = jblk;
                indexw[m] = i;
                m += 1;
            }
        } else {
            // dqds on `|L D Lᵀ|`'s qd array
            const rtol = @log(@as(F, @floatFromInt(in))) * 4 * eps;
            for (0..in - 1) |i| {
                const j = ibegin + i;
                qd[2 * i] = @abs(d[j]);
                qd[2 * i + 1] = e[j] * e[j] * qd[2 * i];
            }
            qd[2 * in - 2] = @abs(d[iend]);
            qd[2 * in - 1] = 0;
            if (lasq.lasq2(F, in, qd[0 .. 4 * in]) != .converged) return error.DqdsFailed;
            for (qd[0..in]) |x| if (x < 0) return error.DqdsFailed;
            for (indl..indu + 1) |i| {
                w[m] = if (sgndef > 0) qd[in - 1 - i] else -qd[i];
                iblock[m] = jblk;
                indexw[m] = i;
                m += 1;
            }
            for (m - mb..m) |i| werr[i] = rtol * @abs(w[i]);
            for (m - mb..m - 1) |i| wgap[i] = @max(0, w[i + 1] - werr[i + 1] - (w[i] + werr[i]));
            wgap[m - 1] = @max(0, (vu - sigma) - (w[m - 1] + werr[m - 1]));
        }
        wbegin = wend + 1;
    }
    return .{ .count = m, .blocks = nsplit, .pivmin = pivmin, .vl = vl, .vu = vu };
}
