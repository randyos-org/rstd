//! `xSTEMR`: selected eigenvalues and eigenvectors of a real symmetric
//! tridiagonal matrix by MRRR, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dstemr.f`, `zstemr.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), over `larre` and `larrv`
//! (#1022). The vectors are real or complex (`zstemr.f`, the same real
//! values). Indices are 0-based. Serial.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const auxiliary = @import("auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const counts = @import("larrc.zig");
const relative = @import("larrr.zig");
const roots_ = @import("larre.zig");
const vectors = @import("larrv.zig");
const refine = @import("larrj.zig");
const two = @import("laev2.zig");

const Allocator = std.mem.Allocator;
const Float = types.Float;
const isComplex = types.isComplex;
const VectorJob = interface.VectorJob;
const SpectrumRange = interface.SpectrumRange;

/// `MINRGP`: the relative gap below which eigenvalues form a cluster.
const minrgp = 1.0e-3;

/// What `stemr` found: `count` eigenvalues in `w`, ascending, with as
/// many vectors; `relative`, whether it computed them to high relative
/// accuracy (the reference's `TRYRAC` on return).
pub const MrrrEigenpairs = struct { count: usize, relative: bool };

/// What `stemr` returns: the range's errors (`.values` with `lo >= hi`,
/// `.indices` not `first <= last < n`); a slice too short (`d`, `w` under
/// `n`, `e` under `n` (the reference's workspace at `e[n - 1]`), `isuppz`
/// under the vectors) or `z`'s leading dimension too small for `n` rows
/// and the vectors' columns; `larre`'s failures (`BisectionFailed`,
/// `NoRepresentation`, `DqdsFailed`; `INFO` 11 to 16) and `larrv`'s
/// (`NoRepresentation`, `Unconverged`; `INFO` 22 and 25); the allocator's.
pub const StemrError = error{ EmptyInterval, IndexOutOfRange, BisectionFailed, NoRepresentation, DqdsFailed, Unconverged } || interface.ShapeError || Allocator.Error;

/// `?STEMR` (`dstemr.f`, `zstemr.f`): the eigenvalues of `T` (diagonal
/// `d`, off-diagonal `e[0 .. n - 1]`; both overwritten) that `range`
/// selects into `w`, ascending, and with `jobz` their orthonormal
/// eigenvectors into `z` (`n x count`, `ldz`), `isuppz[k]` the first and
/// last nonzero rows of vector `k`. `tryrac` asks for high relative
/// accuracy where `T` warrants it (`larrr`). `T` is scaled into `[sqrt(smlnum),
/// min(sqrt(bignum), safmin^(-1/4))]` first, as the reference.
pub fn stemr(allocator: Allocator, comptime T: type, jobz: VectorJob, range: SpectrumRange(Float(T)), n: usize, d: []Float(T), e: []Float(T), w: []Float(T), z: []T, ldz: usize, isuppz: [][2]usize, tryrac: bool) StemrError!MrrrEigenpairs {
    const F = Float(T);
    const wantz = jobz == .compute;
    switch (range) {
        .all => {},
        .values => |v| if (n > 0 and !(v.lo < v.hi)) return error.EmptyInterval,
        .indices => |ix| if (n > 0 and !(ix.first <= ix.last and ix.last < n)) return error.IndexOutOfRange,
    }
    if (d.len < n or e.len < n or w.len < n) return error.SliceTooShort;
    if (n == 0) return .{ .count = 0, .relative = tryrac };
    const safmin = std.math.floatMin(F);
    const eps = std.math.floatEps(F);
    if (wantz) {
        // `NZCMIN`: the vectors' columns
        const cols = switch (range) {
            .all => n,
            .values => |v| counts.larrc(F, .tridiagonal, v.lo, v.hi, d[0..n], e[0 .. n - 1]).count,
            .indices => |ix| ix.last - ix.first + 1,
        };
        try util.holds(z.len, n, cols, ldz);
        if (isuppz.len < cols) return error.SliceTooShort;
    }
    const smlnum = safmin / eps;
    const bignum = 1 / smlnum;
    const rmin = @sqrt(smlnum);
    const rmax = @min(@sqrt(bignum), 1 / @sqrt(@sqrt(safmin)));
    var wl: F = 0;
    var wu: F = 0;
    if (range == .values) {
        wl = range.values.lo;
        wu = range.values.hi;
    }

    if (n == 1) {
        const found = switch (range) {
            .values => wl < d[0] and wu >= d[0],
            else => true,
        };
        if (found) w[0] = d[0];
        if (wantz) {
            z[0] = one(T);
            isuppz[0] = .{ 0, 0 };
        }
        return .{ .count = @intFromBool(found), .relative = tryrac };
    }

    var m: usize = 0;
    var nsplit: usize = 0;
    var rac = tryrac;
    if (n == 2) {
        var r1: F = undefined;
        var r2: F = undefined;
        var cs: F = 0;
        var sn: F = 0;
        if (wantz) {
            const r = two.laev2(F, d[0], e[0], d[1]);
            r1 = r.rt1;
            r2 = r.rt2;
            cs = r.cs1;
            sn = r.sn1;
        } else {
            const r = two.lae2(F, d[0], e[0], d[1]);
            r1 = r.rt1;
            r2 = r.rt2;
        }
        const laeswap = r1 < r2;
        if (laeswap) mem.swap(F, &r1, &r2);
        // the smaller, then the larger
        for ([_]F{ r2, r1 }, [_]bool{ false, true }) |r, upper| {
            const take = switch (range) {
                .all => true,
                .values => r > wl and r <= wu,
                .indices => |ix| if (upper) ix.last == 1 else ix.first == 0,
            };
            if (!take) continue;
            w[m] = r;
            if (wantz) {
                // `rt1`'s vector `(cs, sn)`, the other `(-sn, cs)`
                const first_is_rt1 = upper != laeswap;
                const z0, const z1 = if (first_is_rt1) .{ cs, sn } else .{ -sn, cs };
                z[m * ldz] = real(T, z0);
                z[m * ldz + 1] = real(T, z1);
                // the support as the reference sets it
                isuppz[m] = if (sn != 0) (if (cs != 0) .{ 0, 1 } else .{ 0, 0 }) else .{ 1, 1 };
            }
            m += 1;
        }
    } else {
        // scale `T` into `[rmin, rmax]`
        var scale: F = 1;
        var tnrm: F = 0;
        for (d[0..n]) |x| tnrm = @max(tnrm, @abs(x));
        for (e[0 .. n - 1]) |x| tnrm = @max(tnrm, @abs(x));
        if (tnrm > 0 and tnrm < rmin) {
            scale = rmin / tnrm;
        } else if (tnrm > rmax) scale = rmax / tnrm;
        if (scale != 1) {
            for (d[0..n]) |*x| x.* *= scale;
            for (e[0 .. n - 1]) |*x| x.* *= scale;
            tnrm *= scale;
            wl *= scale;
            wu *= scale;
        }
        // high relative accuracy where `T` warrants it
        rac = rac and relative.larrr(F, d[0..n], e[0 .. n - 1]);
        const thresh = if (rac) eps else -eps;

        const fbuf = try allocator.alloc(F, 8 * n);
        defer allocator.free(fbuf);
        const gers = fbuf[0 .. 2 * n];
        const werr = fbuf[2 * n ..][0..n];
        const wgap = fbuf[3 * n ..][0..n];
        const dcopy = fbuf[4 * n ..][0..n];
        const e2 = fbuf[5 * n ..][0..n];
        const ubuf = try allocator.alloc(usize, 3 * n);
        defer allocator.free(ubuf);
        const isplit = ubuf[0..n];
        const iblock = ubuf[n..][0..n];
        const indexw = ubuf[2 * n ..][0..n];
        if (rac) @memcpy(dcopy, d[0..n]);
        for (0..n - 1) |j| e2[j] = e[j] * e[j];
        e2[n - 1] = 0;
        const rtol1, const rtol2 = if (!wantz) .{ 4 * eps, 4 * eps } else .{ @sqrt(eps), @max(@sqrt(eps) * 5.0e-3, 4 * eps) };
        const sel: SpectrumRange(F) = if (range == .values) .{ .values = .{ .lo = wl, .hi = wu } } else range;
        const r = roots_.larre(allocator, F, sel, d[0..n], e[0..n], e2, rtol1, rtol2, thresh, isplit, w, werr, wgap, iblock, indexw, gers) catch |err| return switch (err) {
            // checked above
            error.EmptyInterval, error.IndexOutOfRange, error.SliceTooShort => unreachable,
            else => |x| x,
        };
        m = r.count;
        nsplit = r.blocks;
        if (wantz) {
            try vectors.larrv(allocator, T, r.vl, d[0..n], e[0..n], r.pivmin, isplit[0..nsplit], m, minrgp, rtol1, rtol2, w, werr, wgap, iblock, indexw, gers, z, ldz, isuppz);
        } else {
            for (0..m) |j| w[j] += e[isplit[iblock[j]] - 1];
        }

        if (rac) {
            // refine the eigenvalues of `T` itself, block by block
            const bwork = try allocator.alloc([2]F, n);
            defer allocator.free(bwork);
            const link = try allocator.alloc(isize, n);
            defer allocator.free(link);
            var ibegin: usize = 0;
            var wbegin: usize = 0;
            if (m > 0) for (0..iblock[m - 1] + 1) |jblk| {
                const iend = isplit[jblk];
                defer ibegin = iend;
                var wend = wbegin;
                while (wend < m and iblock[wend] == jblk) wend += 1;
                if (wend == wbegin) continue;
                defer wbegin = wend;
                const ifirst = indexw[wbegin];
                const ilast = indexw[wend - 1];
                refine.larrj(F, dcopy[ibegin..iend], e2[ibegin .. iend - 1], ifirst, ilast, 4 * eps, ifirst, w[wbegin..], werr[wbegin..], bwork, link, r.pivmin, tnrm);
            };
        }
        if (scale != 1) for (w[0..m]) |*x| {
            x.* *= 1 / scale;
        };
    }

    // ascending, as the blocks leave `w` by block
    if (nsplit > 1 or n == 2) {
        if (!wantz) {
            auxiliary.lasrt(F, .increasing, w[0..m]);
        } else for (0..m -| 1) |j| {
            var best: ?usize = null;
            var tmp = w[j];
            for (j + 1..m) |jj| if (w[jj] < tmp) {
                best = jj;
                tmp = w[jj];
            };
            if (best) |i| {
                w[i] = w[j];
                w[j] = tmp;
                for (0..n) |row| mem.swap(T, &z[row + i * ldz], &z[row + j * ldz]);
                mem.swap([2]usize, &isuppz[i], &isuppz[j]);
            }
        }
    }
    return .{ .count = m, .relative = rac };
}

fn one(comptime T: type) T {
    return real(T, 1);
}

fn real(comptime T: type, x: Float(T)) T {
    return if (comptime isComplex(T)) .{ .re = x, .im = 0 } else x;
}
