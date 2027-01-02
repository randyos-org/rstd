//! `xLARRV`: MRRR's eigenvectors from the representation tree,
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarrv.f`, `zlarrv.f`,
//! OpenBLAS v0.3.34-794-gdbf2c24c9; modified BSD), for `stemr` (#1021).
//! The vectors are real; complex ones (`zlarrv.f`) hold them with zero
//! imaginary parts. The reference's `DOL`, `DOU` subset of the vectors
//! (for parallel callers) is left out: `stemr` asks for all of them.
//! Indices are 0-based; the loops keep the reference's 1-based ones.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const refine = @import("larrb.zig");
const child = @import("larrf.zig");
const twisted = @import("lar1v.zig");

const Allocator = std.mem.Allocator;
const Float = types.Float;
const isComplex = types.isComplex;

/// `MAXITR`: Rayleigh quotient steps per eigenvector before bisection.
const maxitr = 10;

/// What `larrv` returns: `NoRepresentation` (`INFO = -2`: no child
/// representation for a cluster, or a tree deeper than `m`),
/// `Unconverged` (`INFO = 5`: an eigenvector's Rayleigh quotient iteration
/// did not converge), and the allocator's.
pub const LarrvError = error{ NoRepresentation, Unconverged } || Allocator.Error;

/// `DLARRV` (`dlarrv.f`, `zlarrv.f`): the `m` eigenvectors into `z`'s
/// columns (`n` rows, `ldz`), from `larre`'s root representations (`d`
/// their `D`, `l` their `L` with each block's shift at its last row, both
/// `n`; overwritten) and their eigenvalues (`w` within `werr`, gaps
/// `wgap`, block `iblock`, index within it `indexw`, relative to each
/// root; `w` returns them shifted back), through child representations for
/// clusters whose relative gaps are under `minrgp`. `isplit` ends the
/// blocks, `gers` holds the Gershgorin intervals and `vl` bounds the
/// spectrum below, as `larre` returns them (the reference's `VU` is
/// unused). Each vector's nonzero rows are `isuppz[k][0] ..= isuppz[k][1]`.
pub fn larrv(allocator: Allocator, comptime T: type, vl: Float(T), d: []Float(T), l: []Float(T), pivmin: Float(T), isplit: []const usize, m: usize, minrgp: Float(T), rtol1: Float(T), rtol2: Float(T), w: []Float(T), werr: []Float(T), wgap: []Float(T), iblock: []const usize, indexw: []const usize, gers: []const Float(T), z: []T, ldz: usize, isuppz: [][2]usize) LarrvError!void {
    const F = Float(T);
    const n = d.len;
    if (n == 0 or m == 0) return;
    const fbuf = try allocator.alloc(F, 9 * n);
    defer allocator.free(fbuf);
    @memset(fbuf, 0);
    // `WORK`: the eigenvalues relative to the current representation, its
    // `L D` and `L² D`, a child's `D+` and `L+`, scratch
    const wrel = fbuf[0..n];
    const ldv = fbuf[n..][0..n];
    const lld = fbuf[2 * n ..][0..n];
    const dplus = fbuf[3 * n ..][0..n];
    const lplus = fbuf[4 * n ..][0..n];
    const scratch = fbuf[5 * n ..][0 .. 4 * n];
    const bwork = try allocator.alloc([2]F, n);
    defer allocator.free(bwork);
    const link = try allocator.alloc(isize, n);
    defer allocator.free(link);
    // `IWORK`: each eigenvector's twist, and the clusters at two depths
    const twists = try allocator.alloc(?usize, m);
    defer allocator.free(twists);
    @memset(twists, null);
    const clusters = try allocator.alloc([2]usize, 2 * n);
    defer allocator.free(clusters);
    const cls = [2][][2]usize{ clusters[0..n], clusters[n..] };

    const eps = std.math.floatEps(F);
    const rqtol = 2 * eps;
    for (0..m) |j| for (0..n) |i| {
        z[i + j * ldz] = zero(T);
    };

    // 1-based views, as the reference indexes them
    const Z = struct {
        z: []T,
        ldz: usize,
        fn get(s: @This(), i: usize, j: usize) F {
            const v = s.z[(i - 1) + (j - 1) * s.ldz];
            return if (comptime isComplex(T)) v.re else v;
        }
        fn set(s: @This(), i: usize, j: usize, v: F) void {
            s.z[(i - 1) + (j - 1) * s.ldz] = if (comptime isComplex(T)) .{ .re = v, .im = 0 } else v;
        }
        fn col(s: @This(), i: usize, j: usize) []T {
            return s.z[(i - 1) + (j - 1) * s.ldz ..];
        }
    };
    const zv: Z = .{ .z = z, .ldz = ldz };

    var ibegin: usize = 1;
    var wbegin: usize = 1;
    for (0..iblock[m - 1] + 1) |jblk| {
        const iend = isplit[jblk];
        var sigma = l[iend - 1];
        // the block's eigenvalues, `wbegin ..= wend`
        var wend = wbegin - 1;
        while (wend < m and iblock[wend] == jblk) wend += 1;
        if (wend < wbegin) {
            ibegin = iend + 1;
            continue;
        }
        var gl = gers[2 * (ibegin - 1)];
        var gu = gers[2 * (ibegin - 1) + 1];
        for (ibegin + 1..iend + 1) |i| {
            gl = @min(gers[2 * (i - 1)], gl);
            gu = @max(gers[2 * (i - 1) + 1], gu);
        }
        const spdiam = gu - gl;
        const oldien = ibegin - 1;
        const in = iend - ibegin + 1;
        const im = wend - wbegin + 1;
        if (ibegin == iend) {
            zv.set(ibegin, wbegin, 1);
            isuppz[wbegin - 1] = .{ ibegin - 1, ibegin - 1 };
            w[wbegin - 1] += sigma;
            wrel[wbegin - 1] = w[wbegin - 1];
            ibegin = iend + 1;
            wbegin += 1;
            continue;
        }
        @memcpy(wrel[wbegin - 1 .. wend], w[wbegin - 1 .. wend]);
        for (w[wbegin - 1 .. wend]) |*x| x.* += sigma;

        // the block's slices, 0-based from `ibegin`
        const db = d[ibegin - 1 .. iend];
        const lb = l[ibegin - 1 .. iend];
        const ldb = ldv[ibegin - 1 .. iend];
        const lldb = lld[ibegin - 1 .. iend];
        const ww = wrel[wbegin - 1 ..];
        const wg = wgap[wbegin - 1 ..];
        const we = werr[wbegin - 1 ..];
        // `indexw`'s offset: eigenvalue `p` (0-based within the block) is at `p - offset`
        const offset = indexw[wbegin - 1];

        var ndepth: usize = 0;
        var parity: u1 = 1;
        var nclus: usize = 1;
        cls[0][0] = .{ 1, im };
        var idone: usize = 0;
        while (idone < im) {
            if (ndepth > m) return error.NoRepresentation;
            const oldncl = nclus;
            nclus = 0;
            parity = 1 - parity;
            const oldcls = if (parity == 0) cls[0] else cls[1];
            const newcls = if (parity == 0) cls[1] else cls[0];
            for (0..oldncl) |ic| {
                const oldfst = oldcls[ic][0];
                const oldlst = oldcls[ic][1];
                if (ndepth > 0) {
                    // the cluster's representation, kept in `z`'s columns
                    const j = wbegin + oldfst - 1;
                    for (0..in - 1) |k| {
                        db[k] = zv.get(ibegin + k, j);
                        lb[k] = zv.get(ibegin + k, j + 1);
                    }
                    db[in - 1] = zv.get(iend, j);
                    sigma = zv.get(iend, j + 1);
                    for (0..in) |k| {
                        zv.set(ibegin + k, j, 0);
                        zv.set(ibegin + k, j + 1, 0);
                    }
                }
                for (0..in - 1) |k| {
                    const tmp = db[k] * lb[k];
                    ldb[k] = tmp;
                    lldb[k] = tmp * lb[k];
                }
                if (ndepth > 0) {
                    // the cluster's eigenvalues, refined on its representation
                    const p = indexw[wbegin - 1 + oldfst - 1];
                    const q = indexw[wbegin - 1 + oldlst - 1];
                    refine.larrb(F, db, lldb[0 .. in - 1], p, q, rtol1, rtol2, offset, ww, wg, we, bwork, link, pivmin, spdiam, null);
                    if (oldfst > 1) {
                        const a = wbegin + oldfst - 2;
                        wgap[a - 1] = @max(wgap[a - 1], w[a] - werr[a] - w[a - 1] - werr[a - 1]);
                    }
                    if (wbegin + oldlst - 1 < wend) {
                        const a = wbegin + oldlst - 1;
                        wgap[a - 1] = @max(wgap[a - 1], w[a] - werr[a] - w[a - 1] - werr[a - 1]);
                    }
                    for (oldfst..oldlst + 1) |k| w[wbegin + k - 2] = wrel[wbegin + k - 2] + sigma;
                }
                // split the cluster at relative gaps of `minrgp`
                var newfst = oldfst;
                for (oldfst..oldlst + 1) |j| {
                    if (!(j == oldlst or wgap[wbegin + j - 2] >= minrgp * @abs(wrel[wbegin + j - 2]))) continue;
                    const newlst = j;
                    defer newfst = j + 1;
                    const newsiz = newlst - newfst + 1;
                    const newftt = wbegin + newfst - 1;
                    if (newsiz > 1) {
                        // a cluster: its ends refined, then a child representation
                        const lgap = if (newfst == 1) @max(0, w[wbegin - 1] - werr[wbegin - 1] - vl) else wgap[wbegin + newfst - 3];
                        const rgap = wgap[wbegin + newlst - 2];
                        for ([_]usize{ newfst, newlst }) |e| {
                            const p = indexw[wbegin + e - 2];
                            refine.larrb(F, db, lldb[0 .. in - 1], p, p, rqtol, rqtol, offset, ww, wg, we, bwork, link, pivmin, spdiam, null);
                        }
                        const tau = child.larrf(F, db, lb[0 .. in - 1], ldb[0 .. in - 1], newfst - 1, newlst - 1, ww, wg, we, spdiam, lgap, rgap, pivmin, dplus[0..in], lplus[0..in], scratch) catch return error.NoRepresentation;
                        for (0..in - 1) |k| {
                            zv.set(ibegin + k, newftt, dplus[k]);
                            zv.set(ibegin + k, newftt + 1, lplus[k]);
                        }
                        zv.set(iend, newftt, dplus[in - 1]);
                        zv.set(iend, newftt + 1, sigma + tau);
                        for (newfst..newlst + 1) |k| {
                            const a = wbegin + k - 2;
                            var fudge = 3 * eps * @abs(wrel[a]);
                            wrel[a] -= tau;
                            fudge += 4 * eps * @abs(wrel[a]);
                            werr[a] += fudge;
                        }
                        newcls[nclus] = .{ newfst, newlst };
                        nclus += 1;
                        continue;
                    }
                    // a singleton: its vector by `lar1v`, Rayleigh quotient steps, bisection
                    const k = newfst;
                    const windex = wbegin + k - 1;
                    const windmn = @max(windex - 1, 1);
                    const windpl = @min(windex + 1, m);
                    var lambda = wrel[windex - 1];
                    var left = wrel[windex - 1] - werr[windex - 1];
                    var right = wrel[windex - 1] + werr[windex - 1];
                    const indeig = indexw[windex - 1];
                    const lgap = if (k == 1) eps * @max(@abs(left), @abs(right)) else wgap[windmn - 1];
                    const rgap = if (k == im) eps * @max(@abs(left), @abs(right)) else wgap[windex - 1];
                    const gap = @min(lgap, rgap);
                    const gaptol = if (k == 1 or k == im) 0 else gap * eps;
                    var isupmn = in;
                    var isupmx: usize = 1;
                    const savgap = wgap[windex - 1];
                    wgap[windex - 1] = gap;
                    var usedbs = false;
                    var usedrq = false;
                    var needbs = false;
                    const tol = 4 * @log(@as(F, @floatFromInt(in))) * eps;
                    var iter: usize = 0;
                    var bstres: F = 0;
                    var bstw: F = 0;
                    const zcol = zv.col(ibegin, windex)[0..in];
                    var v: twisted.Vector(F) = undefined;
                    while (true) {
                        if (needbs) {
                            usedbs = true;
                            refine.larrb(F, db, lldb[0 .. in - 1], indeig, indeig, 0, 2 * eps, offset, ww, wg, we, bwork, link, pivmin, spdiam, twists[windex - 1]);
                            lambda = wrel[windex - 1];
                            twists[windex - 1] = null;
                        }
                        v = twisted.lar1v(T, 0, in - 1, lambda, db, lb[0 .. in - 1], ldb[0 .. in - 1], lldb[0 .. in - 1], pivmin, gaptol, zcol, !usedbs, twists[windex - 1], scratch);
                        twists[windex - 1] = v.r;
                        if (iter == 0 or v.resid < bstres) {
                            bstres = v.resid;
                            bstw = lambda;
                        }
                        isupmn = @min(isupmn, v.isuppz[0] + 1);
                        isupmx = @max(isupmx, v.isuppz[1] + 1);
                        iter += 1;
                        if (v.resid > tol * gap and @abs(v.rqcorr) > rqtol * @abs(lambda) and !usedbs) {
                            // the reference's `INDEIG <= NEGCNT`, 1-based
                            const sgndef: F = if (indeig + 1 <= v.negcnt.?) -1 else 1;
                            if (v.rqcorr * sgndef >= 0 and lambda + v.rqcorr <= right and lambda + v.rqcorr >= left) {
                                usedrq = true;
                                if (sgndef == 1) left = lambda else right = lambda;
                                wrel[windex - 1] = 0.5 * (right + left);
                                lambda += v.rqcorr;
                                werr[windex - 1] = 0.5 * (right - left);
                            } else needbs = true;
                            if (right - left < rqtol * @abs(lambda)) {
                                usedbs = true;
                            } else if (iter < maxitr) {} else if (iter == maxitr) {
                                needbs = true;
                            } else return error.Unconverged;
                            continue;
                        }
                        if (usedrq and usedbs and bstres <= v.resid) {
                            lambda = bstw;
                            v = twisted.lar1v(T, 0, in - 1, lambda, db, lb[0 .. in - 1], ldb[0 .. in - 1], lldb[0 .. in - 1], pivmin, gaptol, zcol, !usedbs, twists[windex - 1], scratch);
                            twists[windex - 1] = v.r;
                        }
                        wrel[windex - 1] = lambda;
                        break;
                    }
                    // the support in `T`'s rows, zeros around it, normalized
                    const zfrom = v.isuppz[0] + 1 + oldien;
                    const zto = v.isuppz[1] + 1 + oldien;
                    isuppz[windex - 1] = .{ zfrom - 1, zto - 1 };
                    isupmn += oldien;
                    isupmx += oldien;
                    for (isupmn..zfrom) |ii| zv.set(ii, windex, 0);
                    for (zto + 1..isupmx + 1) |ii| zv.set(ii, windex, 0);
                    for (zfrom..zto + 1) |ii| zv.set(ii, windex, zv.get(ii, windex) * v.nrminv);
                    w[windex - 1] = lambda + sigma;
                    if (k > 1) wgap[windmn - 1] = @max(wgap[windmn - 1], w[windex - 1] - werr[windex - 1] - w[windmn - 1] - werr[windmn - 1]);
                    if (windex < wend) wgap[windex - 1] = @max(savgap, w[windpl - 1] - werr[windpl - 1] - w[windex - 1] - werr[windex - 1]);
                    idone += 1;
                }
            }
            ndepth += 1;
        }
        ibegin = iend + 1;
        wbegin = wend + 1;
    }
}

fn zero(comptime T: type) T {
    return if (comptime isComplex(T)) .{ .re = 0, .im = 0 } else 0;
}
