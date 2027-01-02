//! `xLARRD`: selected eigenvalues of a symmetric tridiagonal matrix by
//! bisection to a relative accuracy, for MRRR's `larre` (#1017),
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dlarrd.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), over `laebz.zig`'s scalar loop
//! (`ILAENV(1, 'DSTEBZ')` is 1, as for `stebz`). Indices are 0-based.
//! Serial.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const strided = rstd.math.kernels.blas.strided;
const interface = @import("interface.zig");
const bisection = @import("laebz.zig");

const Allocator = std.mem.Allocator;
const SpectrumRange = interface.SpectrumRange;
const SpectrumOrder = interface.SpectrumOrder;
const laebz = bisection.laebz;

/// `FUDGE`: how far the Gershgorin bounds are widened.
const fudge = 2;

/// What `larrd` found: `count` eigenvalues in `w`, each within `werr` of
/// the midpoint; `(wl, wu]` the interval searched (for `.indices`, as
/// bisection found it; for `n = 1`, `d[0]` both). `incomplete` is the
/// reference's `INFO = 2`: fewer eigenvalues than asked, as `stebz`'s.
pub fn Bisected(comptime F: type) type {
    return struct { count: usize, wl: F, wu: F, incomplete: bool = false };
}

/// What `larrd` returns: the range's errors, a slice too short,
/// `IntervalTooSmall` (`INFO = 4`, as `stebz`'s), `Unconverged` where
/// `laebz` did not narrow an interval in its iterations (the reference
/// returns that `INFO` at once), and the allocator's.
pub const LarrdError = error{ EmptyInterval, IndexOutOfRange, IntervalTooSmall, Unconverged } || strided.SliceError || Allocator.Error;

/// `DLARRD` (`dlarrd.f`): the eigenvalues of `T` (diagonal `d`, `n`;
/// off-diagonal `e` and its squares `e2`, `n - 1`) that `range` selects,
/// to within `reltol` relatively (or `2 fudge (uflow + pivmin)`), from the
/// Gershgorin intervals `gers` (`2 n`: row `i`'s `[gers[2i], gers[2i +
/// 1]]`). `T` is split into blocks already, `isplit[b]` one past block
/// `b`'s last row; `iblock[k]` is `w[k]`'s block and `indexw[k]` its index
/// within it. `order` sorts `w` ascending or leaves it by block. `w`,
/// `werr`, `iblock` and `indexw` hold `n`.
pub fn larrd(allocator: Allocator, comptime F: type, range: SpectrumRange(F), order: SpectrumOrder, gers: []const F, reltol: F, d: []const F, e: []const F, e2: []const F, pivmin: F, isplit: []const usize, w: []F, werr: []F, iblock: []usize, indexw: []usize) LarrdError!Bisected(F) {
    const n = d.len;
    switch (range) {
        .all => {},
        .values => |v| if (!(v.lo < v.hi)) return error.EmptyInterval,
        .indices => |ix| if (n > 0 and !(ix.first <= ix.last and ix.last < n)) return error.IndexOutOfRange,
    }
    if (n == 0) return .{ .count = 0, .wl = 0, .wu = 0 };
    if (e.len < n - 1 or e2.len < n - 1 or gers.len < 2 * n or w.len < n or werr.len < n or iblock.len < n or indexw.len < n or isplit.len == 0) return error.SliceTooShort;
    var sel = range;
    if (sel == .indices and sel.indices.first == 0 and sel.indices.last == n - 1) sel = .all;
    const eps = std.math.floatEps(F);
    const uflow = std.math.floatMin(F);

    if (n == 1) {
        const found = switch (sel) {
            .all => true,
            .values => |v| d[0] > v.lo and d[0] <= v.hi,
            .indices => |ix| ix.first == 0 and ix.last == 0,
        };
        if (!found) return .{ .count = 0, .wl = d[0], .wu = d[0] };
        w[0] = d[0];
        werr[0] = 0;
        iblock[0] = 0;
        indexw[0] = 0;
        return .{ .count = 1, .wl = d[0], .wu = d[0] };
    }

    // the global Gershgorin interval, widened
    var gl = d[0];
    var gu = d[0];
    for (0..n) |i| {
        gl = @min(gl, gers[2 * i]);
        gu = @max(gu, gers[2 * i + 1]);
    }
    const tnorm = @max(@abs(gl), @abs(gu));
    const nf: F = @floatFromInt(n);
    gl = gl - fudge * tnorm * eps * nf - fudge * 2 * pivmin;
    gu = gu + fudge * tnorm * eps * nf + fudge * 2 * pivmin;
    const rtoli = reltol;
    const atoli = fudge * 2 * uflow + fudge * 2 * pivmin;

    // `(wl, wu]`, and for `.indices` the inner ends `wlu`, `wul`
    var wl: F = 0;
    var wu: F = 0;
    var wlu: F = 0;
    var wul: F = 0;
    var nwl: isize = 0;
    var nwu: isize = 0;
    switch (sel) {
        .all => {
            wl = gl;
            wu = gu;
        },
        .values => |v| {
            wl = v.lo;
            wu = v.hi;
        },
        .indices => |ix| {
            var fab = [2][2]F{ .{ gl, gu }, .{ gl, gu } };
            const top: isize = @intCast(n + 1);
            var fnab = [2][2]isize{ .{ -1, top }, .{ -1, top } };
            var fc = [2]F{ gl, gu };
            const last: isize = @intCast(ix.last + 1);
            var nval = [2]isize{ @intCast(ix.first), last };
            const found = laebz(F, .find, bisection.iterations(F, tnorm, pivmin), 2, atoli, rtoli, pivmin, d, e2, .{ .ab = &fab, .nab = &fnab, .c = &fc, .nval = &nval });
            if (found.unconverged != 0) return error.Unconverged;
            // `laebz` may have swapped the two
            const lo: usize, const hi: usize = if (nval[1] == last) .{ 0, 1 } else .{ 1, 0 };
            wl = fab[lo][0];
            wlu = fab[lo][1];
            nwl = fnab[lo][0];
            wu = fab[hi][1];
            wul = fab[hi][0];
            nwu = fnab[hi][1];
            const ni: isize = @intCast(n);
            if (nwl < 0 or nwl >= ni or nwu < 1 or nwu > ni) return error.IntervalTooSmall;
        },
    }

    // `MMAX` intervals for one block, as the reference's workspace holds
    const ab = try allocator.alloc([2]F, n);
    defer allocator.free(ab);
    const nab = try allocator.alloc([2]isize, n);
    defer allocator.free(nab);
    const c = try allocator.alloc(F, n);
    defer allocator.free(c);

    var m: usize = 0;
    nwl = 0;
    nwu = 0;
    var iend: usize = 0;
    for (isplit, 0..) |end, jb| {
        const ibegin = iend;
        iend = end;
        const in = iend - ibegin;
        if (in == 1) {
            const v = d[ibegin] - pivmin;
            if (wl >= v) nwl += 1;
            if (wu >= v) nwu += 1;
            if (sel == .all or (wl < v and wu >= v)) {
                w[m] = d[ibegin];
                werr[m] = 0;
                iblock[m] = jb;
                indexw[m] = 0;
                m += 1;
            }
        } else {
            var bl = d[ibegin];
            var bu = d[ibegin];
            for (ibegin..iend) |j| {
                bl = @min(bl, gers[2 * j]);
                bu = @max(bu, gers[2 * j + 1]);
            }
            const inf: F = @floatFromInt(in);
            bl = bl - fudge * tnorm * eps * inf - fudge * pivmin;
            bu = bu + fudge * tnorm * eps * inf + fudge * pivmin;
            if (sel != .all) {
                if (bu < wl) {
                    nwl += @intCast(in);
                    nwu += @intCast(in);
                    continue;
                }
                bl = @max(bl, wl);
                bu = @min(bu, wu);
                if (bl >= bu) continue;
            }
            const db = d[ibegin..iend];
            const eb = e2[ibegin .. iend - 1];
            const iv: bisection.Intervals(F) = .{ .ab = ab[0..in], .nab = nab[0..in], .c = c[0..in] };
            ab[0] = .{ bl, bu };
            const im = laebz(F, .count, 0, 1, atoli, rtoli, pivmin, db, eb, iv).mout;
            nwl += nab[0][0];
            nwu += nab[0][1];
            const iwoff: isize = @as(isize, @intCast(m)) - nab[0][0];
            const out = laebz(F, .bisect, bisection.iterations(F, bu - bl, pivmin), 1, atoli, rtoli, pivmin, db, eb, iv);
            if (out.unconverged != 0) return error.Unconverged;
            for (0..out.mout) |j| {
                const mid = 0.5 * (ab[j][0] + ab[j][1]);
                const half = 0.5 * @abs(ab[j][0] - ab[j][1]);
                const from: usize = @intCast(nab[j][0] + iwoff);
                const to: usize = @intCast(nab[j][1] + iwoff);
                for (from..to) |je| {
                    w[je] = mid;
                    werr[je] = half;
                    indexw[je] = @intCast(@as(isize, @intCast(je)) - iwoff);
                    iblock[je] = jb;
                }
            }
            m += im;
        }
    }

    var incomplete = false;
    if (sel == .indices) {
        const ix = sel.indices;
        var idiscl: isize = @as(isize, @intCast(ix.first)) - nwl;
        var idiscu: isize = nwu - @as(isize, @intCast(ix.last + 1));
        if (idiscl > 0) {
            var im: usize = 0;
            for (0..m) |je| {
                if (w[je] <= wlu and idiscl > 0) {
                    idiscl -= 1;
                } else {
                    move(F, w, werr, iblock, indexw, im, je);
                    im += 1;
                }
            }
            m = im;
        }
        if (idiscu > 0) {
            // from the top down, then back to the front
            var im = m;
            var je = m;
            while (je > 0) {
                je -= 1;
                if (w[je] >= wul and idiscu > 0) {
                    idiscu -= 1;
                } else {
                    im -= 1;
                    move(F, w, werr, iblock, indexw, im, je);
                }
            }
            for (im..m, 0..) |from, to| move(F, w, werr, iblock, indexw, to, from);
            m -= im;
        }
        if (idiscl > 0 or idiscu > 0) {
            // the reference's `IBLOCK = 0`: dropped
            const killed = std.math.maxInt(usize);
            if (idiscl > 0) {
                var wkill = wu;
                for (0..@as(usize, @intCast(idiscl))) |_| {
                    var iw: ?usize = null;
                    for (0..m) |k| if (iblock[k] != killed and (w[k] < wkill or iw == null)) {
                        iw = k;
                        wkill = w[k];
                    };
                    if (iw) |k| iblock[k] = killed;
                }
            }
            if (idiscu > 0) {
                var wkill = wl;
                for (0..@as(usize, @intCast(idiscu))) |_| {
                    var iw: ?usize = null;
                    for (0..m) |k| if (iblock[k] != killed and (w[k] >= wkill or iw == null)) {
                        iw = k;
                        wkill = w[k];
                    };
                    if (iw) |k| iblock[k] = killed;
                }
            }
            var im: usize = 0;
            for (0..m) |k| if (iblock[k] != killed) {
                move(F, w, werr, iblock, indexw, im, k);
                im += 1;
            };
            m = im;
        }
        incomplete = idiscl < 0 or idiscu < 0;
    }
    switch (sel) {
        .all => incomplete = incomplete or m != n,
        .indices => |ix| incomplete = incomplete or m != ix.last - ix.first + 1,
        .values => {},
    }

    // `ORDER = 'E'`: a selection sort, as the reference's
    if (order == .ascending and isplit.len > 1) for (0..m -| 1) |je| {
        var ie: ?usize = null;
        var t = w[je];
        for (je + 1..m) |j| if (w[j] < t) {
            ie = j;
            t = w[j];
        };
        if (ie) |k| {
            mem.swap(F, &w[k], &w[je]);
            mem.swap(F, &werr[k], &werr[je]);
            mem.swap(usize, &iblock[k], &iblock[je]);
            mem.swap(usize, &indexw[k], &indexw[je]);
        }
    };
    return .{ .count = m, .wl = wl, .wu = wu, .incomplete = incomplete };
}

/// Entry `from` of the four outputs to `to`.
inline fn move(comptime F: type, w: []F, werr: []F, iblock: []usize, indexw: []usize, to: usize, from: usize) void {
    w[to] = w[from];
    werr[to] = werr[from];
    iblock[to] = iblock[from];
    indexw[to] = indexw[from];
}
