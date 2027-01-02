//! `?SYEVR`, `?HEEVR`: selected eigenvalues and eigenvectors of a symmetric
//! (Hermitian) matrix, MRRR for all of them, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dsyevr.f`, `zheevr.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), over `sytrd`, `stemr`, `stebz`,
//! `stein` and `ormtr` (#1023). The reference's `DSTERF` is
//! `tridiag_evd.zig`'s QR algorithm, as in `syevx.zig`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const norm_structured = @import("norm_structured.zig");
const tevd = @import("tridiag_evd.zig");
const tridiagonalize = @import("sytrd.zig");
const mrrr = @import("stemr.zig");
const bisect = @import("stebz.zig");
const inverse_iteration = @import("stein.zig");
const syevx_mod = @import("syevx.zig");
const stevx_mod = @import("stevx.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Uplo = types.Uplo;
const VectorJob = interface.VectorJob;
const SpectrumRange = interface.SpectrumRange;

/// `syevx`'s: `count` eigenvalues in `w`, ascending, and with them the
/// vectors; `unconverged` vectors of `stein`'s (the reference's `INFO`
/// then), `stebz`'s flags.
pub const SelectedEigenpairs = syevx_mod.SelectedEigenpairs;

/// What `syevr` returns: `syevx`'s errors, `isuppz` too short counting
/// among the slices.
pub const SyevrError = syevx_mod.SyevxError;

/// `?SYEVR`, `?HEEVR` (`dsyevr.f`, `zheevr.f`): the eigenvalues of the `n
/// x n` symmetric (Hermitian) `A`, its `uplo` triangle read, that `range`
/// selects, and with `jobz` their orthonormal eigenvectors. Every
/// eigenvalue (`.all`, or `.indices` of all of them) goes to `stemr`
/// (MRRR), to high relative accuracy where `abstol <= 2 n eps`, its vectors'
/// supports in `isuppz` (`count` long, or not read for no vectors);
/// otherwise, or if MRRR fails, `stebz` to `abstol` and `stein`, as
/// `syevx`, `isuppz` then untouched. `A` is overwritten by `sytrd`'s
/// reduction; one whose largest entry is outside `[sqrt(smlnum),
/// min(sqrt(bignum), safmin^(-1/4))]` is scaled into it first.
pub fn syevr(allocator: Allocator, io: Io, comptime T: type, jobz: VectorJob, range: SpectrumRange(Float(T)), uplo: Uplo, n: usize, a: []T, lda: usize, abstol: Float(T), w: []Float(T), z: []T, ldz: usize, isuppz: [][2]usize) SyevrError!SelectedEigenpairs {
    comptime ops.requireFloat(T, "syevr");
    const F = Float(T);
    const wantz = jobz == .compute;
    try interface.holdsTriangle(uplo, n, a.len, lda);
    switch (range) {
        .all => {},
        .values => |v| if (n > 0 and !(v.lo < v.hi)) return error.EmptyInterval,
        .indices => |ix| if (n > 0 and !(ix.first <= ix.last and ix.last < n)) return error.IndexOutOfRange,
    }
    if (w.len < n) return error.SliceTooShort;
    const every = range == .all or (range == .indices and range.indices.first == 0 and range.indices.last == n - 1);
    const most = switch (range) {
        .indices => |ix| if (n > 0) ix.last - ix.first + 1 else 0,
        else => n,
    };
    if (wantz) {
        try util.holds(z.len, n, most, ldz);
        if (every and isuppz.len < n) return error.SliceTooShort;
    }
    if (n == 0) return .{ .count = 0 };
    if (n == 1) {
        const a00 = ops.re(T, a[0]);
        const found = switch (range) {
            .values => |v| v.lo < a00 and v.hi >= a00,
            else => true,
        };
        if (found) w[0] = a00;
        if (wantz) {
            z[0] = ops.one(T);
            if (isuppz.len > 0) isuppz[0] = .{ 0, 0 };
        }
        return .{ .count = @intFromBool(found) };
    }

    // `ISCALE`: into `[rmin, rmax]`
    const safmin = std.math.floatMin(F);
    const eps = std.math.floatEps(F);
    const smlnum = safmin / eps;
    const bignum = 1 / smlnum;
    const rmin = @sqrt(smlnum);
    const rmax = @min(@sqrt(bignum), 1 / @sqrt(@sqrt(safmin)));
    const anrm = (if (comptime isComplex(T)) norm_structured.lanhe else norm_structured.lansy)(allocator, io, T, .max_abs, uplo, n, a, lda) catch |e| switch (e) {
        error.UnsupportedUplo, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
        error.OutOfMemory => |x| return x,
    };
    var sigma: F = 1;
    if (anrm > 0 and anrm < rmin) {
        sigma = rmin / anrm;
    } else if (anrm > rmax) {
        sigma = rmax / anrm;
    }
    const iscale = sigma != 1 and sigma > 0;
    var abstll = abstol;
    var sel = range;
    if (iscale) {
        for (0..n) |j| {
            const col = if (uplo == .l) a[j + j * lda .. n + j * lda] else a[j * lda .. j + 1 + j * lda];
            for (col) |*x| x.* = ops.mulReal(T, x.*, sigma);
        }
        if (abstol > 0) abstll = abstol * sigma;
        if (sel == .values) sel = .{ .values = .{ .lo = sel.values.lo * sigma, .hi = sel.values.hi * sigma } };
    }

    // `d`, `e` and their copies for `stemr` or the QR algorithm; `tau`
    const d = try allocator.alloc(F, 4 * n);
    defer allocator.free(d);
    const e = d[n..][0 .. n - 1];
    const dd = d[2 * n ..][0..n];
    const ee = d[3 * n ..][0..n];
    const tau = try allocator.alloc(T, n - 1);
    defer allocator.free(tau);
    try tridiagonalize.sytrd(allocator, io, T, uplo, n, a, lda, d[0..n], e, tau);

    var out: SelectedEigenpairs = .{ .count = 0 };
    var done = false;
    if (every) {
        @memcpy(ee[0 .. n - 1], e);
        if (!wantz) {
            @memcpy(w[0..n], d[0..n]);
            done = if (tevd.qrAlgorithm(F, w[0..n], ee[0 .. n - 1], null)) true else |_| false;
        } else {
            @memcpy(dd, d[0..n]);
            const tryrac = abstol <= 2 * @as(F, @floatFromInt(n)) * eps;
            if (mrrr.stemr(allocator, T, .compute, .all, n, dd, ee, w[0..n], z, ldz, isuppz, tryrac)) |_| {
                try syevx_mod.applyQ(allocator, io, T, uplo, n, n, a, lda, tau, z, ldz);
                done = true;
            } else |err| switch (err) {
                error.OutOfMemory => |x| return x,
                // the shapes checked above
                error.EmptyInterval, error.IndexOutOfRange, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
                // the reference falls back to bisection
                error.BisectionFailed, error.NoRepresentation, error.DqdsFailed, error.Unconverged => {},
            }
        }
        if (done) out.count = n;
    }
    if (!done) {
        const iblock = try allocator.alloc(usize, 3 * n);
        defer allocator.free(iblock);
        const isplit = iblock[n..][0..n];
        const ifail = iblock[2 * n ..][0..n];
        const found = bisect.stebz(allocator, F, sel, if (wantz) .by_block else .ascending, d[0..n], e, abstll, w[0..n], iblock[0..n], isplit) catch |err| switch (err) {
            // checked above, or sized above
            error.EmptyInterval, error.IndexOutOfRange, error.SliceTooShort => unreachable,
            error.IntervalTooSmall, error.OutOfMemory => |x| return x,
        };
        out = .{ .count = found.count, .values_unconverged = found.unconverged, .incomplete = found.incomplete };
        if (wantz and !found.incomplete) {
            out.unconverged = inverse_iteration.stein(allocator, io, T, d[0..n], e, w[0..found.count], iblock[0..found.count], isplit, z, ldz, ifail) catch |err| switch (err) {
                // `stebz`'s order, sized above
                error.TooManyEigenvalues, error.BlocksOutOfOrder, error.EigenvaluesOutOfOrder, error.SplitOutOfOrder, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
                error.OutOfMemory => |x| return x,
            };
            try syevx_mod.applyQ(allocator, io, T, uplo, n, found.count, a, lda, tau, z, ldz);
            // ascending, the vectors with them (`ORDER = 'B'` left them by block)
            try stevx_mod.sortAscending(allocator, T, n, w[0..found.count], z, ldz, ifail, out.unconverged);
        }
    }
    const m = out.count;
    if (iscale) for (w[0..m]) |*x| {
        x.* /= sigma;
    };
    return out;
}

/// `syevr`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn syevrWith(cache: *ScratchCache, io: Io, comptime T: type, jobz: VectorJob, range: SpectrumRange(Float(T)), uplo: Uplo, n: usize, a: []T, lda: usize, abstol: Float(T), w: []Float(T), z: []T, ldz: usize, isuppz: [][2]usize) SyevrError!SelectedEigenpairs {
    return syevr(cache.allocator(), io, T, jobz, range, uplo, n, a, lda, abstol, w, z, ldz, isuppz);
}
