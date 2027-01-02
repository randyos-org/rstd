//! `xSTEVX`: selected eigenvalues and eigenvectors of a real symmetric
//! tridiagonal matrix, Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dstevx.f`,
//! OpenBLAS v0.3.34-317; modified BSD), over `stebz` and `stein`. The
//! reference's `DSTERF` and `DSTEQR` path is `tridiag_evd.zig`'s QR
//! algorithm, as in `syevx.zig`. Indices are 0-based. For `bdsvdx` (#984).

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const tevd = @import("tridiag_evd.zig");
const bisect = @import("stebz.zig");
const inverse_iteration = @import("stein.zig");
const syevx_mod = @import("syevx.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const Mat = ops.Mat;
const VectorJob = interface.VectorJob;
const SpectrumRange = interface.SpectrumRange;

/// `syevx`'s: `count` eigenvalues, ascending, and with them the vectors.
pub const SelectedEigenpairs = syevx_mod.SelectedEigenpairs;

/// What `stevx` returns: `stebz`'s range errors and `IntervalTooSmall`; a
/// slice too short (`d`, `w` and, for vectors, `ifail` under `n`, `e` under
/// `n - 1`, `z` under its columns: `n`, or `last - first + 1` for
/// `.indices`) or a leading dimension too small; the allocator's.
pub const StevxError = error{ EmptyInterval, IndexOutOfRange, IntervalTooSmall } || interface.ShapeError || Allocator.Error;

/// `?STEVX` (`dstevx.f`): the eigenvalues of the symmetric tridiagonal `T`
/// (diagonal `d`, `n`; off-diagonal `e`, `n - 1`) that `range` selects, each
/// to within `abstol` (as `stebz`), and with `jobz` their orthonormal
/// eigenvectors in `z` (`n x count`). `T` outside `[sqrt(smlnum),
/// min(sqrt(bignum), safmin^(-1/4))]` in its largest entry is scaled into it
/// first, in place in `d` and `e`, as the reference. `ifail` lists the
/// unconverged vectors' columns, as `syevx`'s.
pub fn stevx(allocator: Allocator, io: Io, comptime F: type, jobz: VectorJob, range: SpectrumRange(F), n: usize, d: []F, e: []F, abstol: F, w: []F, z: []F, ldz: usize, ifail: []usize) StevxError!SelectedEigenpairs {
    comptime ops.requireReal(F, "stevx");
    const wantz = jobz == .compute;
    switch (range) {
        .all => {},
        .values => |v| if (n > 0 and !(v.lo < v.hi)) return error.EmptyInterval,
        .indices => |ix| if (n > 0 and !(ix.first <= ix.last and ix.last < n)) return error.IndexOutOfRange,
    }
    if (d.len < n or e.len < n -| 1 or w.len < n) return error.SliceTooShort;
    const most = switch (range) {
        .indices => |ix| if (n > 0) ix.last - ix.first + 1 else 0,
        else => n,
    };
    if (wantz) {
        try util.holds(z.len, n, most, ldz);
        if (ifail.len < n) return error.SliceTooShort;
    }
    if (n == 0) return .{ .count = 0 };
    if (n == 1) {
        const found = switch (range) {
            .values => |v| v.lo < d[0] and v.hi >= d[0],
            else => true,
        };
        if (found) w[0] = d[0];
        if (wantz) z[0] = 1;
        return .{ .count = @intFromBool(found) };
    }

    // `ISCALE`: into `[rmin, rmax]`
    const safmin = std.math.floatMin(F);
    // `DLAMCH('P')`
    const eps = std.math.floatEps(F);
    const smlnum = safmin / eps;
    const bignum = 1 / smlnum;
    const rmin = @sqrt(smlnum);
    const rmax = @min(@sqrt(bignum), 1 / @sqrt(@sqrt(safmin)));
    // `DLANST('M')`
    var tnrm: F = 0;
    for (d[0..n]) |x| tnrm = @max(tnrm, @abs(x));
    for (e[0 .. n - 1]) |x| tnrm = @max(tnrm, @abs(x));
    var sigma: F = 1;
    var iscale = false;
    if (tnrm > 0 and tnrm < rmin) {
        iscale = true;
        sigma = rmin / tnrm;
    } else if (tnrm > rmax) {
        sigma = rmax / tnrm;
        iscale = sigma > 0;
    }
    var abstll = abstol;
    var sel = range;
    if (iscale) {
        for (d[0..n]) |*x| x.* *= sigma;
        for (e[0 .. n - 1]) |*x| x.* *= sigma;
        if (abstol > 0) abstll = @max(@min(abstol, tnrm) * sigma, safmin);
        if (sel == .values) sel = .{ .values = .{ .lo = sel.values.lo * sigma, .hi = sel.values.hi * sigma } };
    }

    var out: SelectedEigenpairs = .{ .count = 0 };
    const every = sel == .all or (sel == .indices and sel.indices.first == 0 and sel.indices.last == n - 1);
    var fast = false;
    if (every and abstol <= 0) {
        const ee = try allocator.alloc(F, n - 1);
        defer allocator.free(ee);
        @memcpy(w[0..n], d[0..n]);
        @memcpy(ee, e[0 .. n - 1]);
        const zm: ?Mat(F) = if (wantz) .{ .ptr = z.ptr, .rows = n, .cols = n, .ld = ldz } else null;
        fast = if (tevd.qrAlgorithm(F, w[0..n], ee, zm)) true else |_| false;
        if (fast) out.count = n;
    }
    if (!fast) {
        const iblock = try allocator.alloc(usize, 2 * n);
        defer allocator.free(iblock);
        const isplit = iblock[n..];
        const found = bisect.stebz(allocator, F, sel, if (wantz) .by_block else .ascending, d[0..n], e[0 .. n - 1], abstll, w[0..n], iblock[0..n], isplit) catch |err| switch (err) {
            // checked above
            error.EmptyInterval, error.IndexOutOfRange, error.SliceTooShort => unreachable,
            error.IntervalTooSmall, error.OutOfMemory => |x| return x,
        };
        out = .{ .count = found.count, .values_unconverged = found.unconverged, .incomplete = found.incomplete };
        if (wantz and !found.incomplete) {
            out.unconverged = inverse_iteration.stein(allocator, io, F, d[0..n], e[0 .. n - 1], w[0..found.count], iblock[0..found.count], isplit, z, ldz, ifail) catch |err| switch (err) {
                // `stebz`'s order, sized above
                error.TooManyEigenvalues, error.BlocksOutOfOrder, error.EigenvaluesOutOfOrder, error.SplitOutOfOrder, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
                error.OutOfMemory => |x| return x,
            };
        }
    }
    const m = out.count;
    if (iscale) for (w[0..m]) |*x| {
        x.* *= 1 / sigma;
    };
    if (wantz and !fast and !out.incomplete) try sortAscending(allocator, F, n, w[0..m], z, ldz, ifail, out.unconverged);
    return out;
}

/// `w` ascending (`ORDER = 'B'` leaves it by block), `z`'s columns (`rows`
/// long) with it, and `ifail`'s first `unconverged` columns where theirs
/// end up: `dstevx.f`'s and `dsyevx.f`'s sort.
pub fn sortAscending(allocator: Allocator, comptime T: type, rows: usize, w: []Float(T), z: []T, ldz: usize, ifail: []usize, unconverged: usize) Allocator.Error!void {
    const m = w.len;
    const failed = try allocator.alloc(bool, m);
    defer allocator.free(failed);
    @memset(failed, false);
    for (ifail[0..unconverged]) |j| failed[j] = true;
    for (0..m -| 1) |j| {
        var best: ?usize = null;
        var t = w[j];
        for (j + 1..m) |jj| if (w[jj] < t) {
            best = jj;
            t = w[jj];
        };
        if (best) |i| {
            mem.swap(Float(T), &w[i], &w[j]);
            mem.swap(bool, &failed[i], &failed[j]);
            for (0..rows) |r| mem.swap(T, &z[r + i * ldz], &z[r + j * ldz]);
        }
    }
    var k: usize = 0;
    for (failed, 0..) |f, j| if (f) {
        ifail[k] = j;
        k += 1;
    };
}
