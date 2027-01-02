//! `xBDSVDX`: selected singular values, and vectors, of a bidiagonal matrix
//! as eigenpairs of its Golub-Kahan tridiagonal `T_GK` (order `2n`, zero
//! diagonal, `d` and `e` interleaved off it), Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dbdsvdx.f`, OpenBLAS v0.3.34-317; modified BSD), over
//! `stevx.zig`. The reference's 1-based indices are kept, through `at`. For
//! `gesvdx` (#984, #985).

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");
const tridiagonal = @import("stevx.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Uplo = types.Uplo;
const VectorJob = interface.VectorJob;
const SpectrumRange = interface.SpectrumRange;

/// `dbdsvdx.f`'s `FUDGE`: how far the `.indices` interval is widened, in
/// units of `smax ulp n`.
const fudge = 2;

/// What `bdsvdx` returns: `EmptyInterval` for `.values` not `lo < hi`,
/// `NegativeBound` for its `lo < 0`, `IndexOutOfRange` for `.indices` not
/// `first <= last < n`; `NoConvergence` for `stevx`'s failures (the
/// reference's `INFO` 1 to `2n`), `ZeroNormVector` for its `2n + 1` (a
/// vector's half came out zero); `IntervalTooSmall` as `stebz`; a reversed
/// `uplo`; a slice too short (`d`, `s` under `n`, `e` under `n - 1`, for
/// vectors `z` under `2n x (n + 1)`) or a leading dimension too small; the
/// allocator's and cancellation.
pub const BdsvdxError = error{ EmptyInterval, NegativeBound, IndexOutOfRange, IntervalTooSmall, NoConvergence, ZeroNormVector } || interface.UploError || interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `?BDSVDX` (`dbdsvdx.f`): the singular values of the `n x n` bidiagonal
/// `B` (diagonal `d`; off-diagonal `e`, above it for `uplo` `.u`, below for
/// `.l`) that `range` selects, descending in `s`: `.values` those in `(lo,
/// hi]`, `.indices` the `first`-th to `last`-th largest (0-based). With
/// `jobz` `.compute`, column `j` of `z` (`2n x (n + 1)`, the last column
/// scratch) holds `u_j` in its first `n` rows and `v_j` in the rest, `B v_j =
/// s_j u_j`. Entries of `d` and `e` below `tol smin` are set to zero first,
/// as the reference. Returns the count found.
pub fn bdsvdx(allocator: Allocator, io: Io, comptime F: type, uplo: Uplo, jobz: VectorJob, range: SpectrumRange(F), n: usize, d: []F, e: []F, s: []F, z: []F, ldz: usize) BdsvdxError!usize {
    comptime ops.requireReal(F, "bdsvdx");
    const wantz = jobz == .compute;
    const lower = switch (uplo) {
        .u => false,
        .l => true,
        .v, .m => return error.UnsupportedUplo,
    };
    if (n > 0) switch (range) {
        .all => {},
        .values => |v| {
            if (v.lo < 0) return error.NegativeBound;
            if (!(v.lo < v.hi)) return error.EmptyInterval;
        },
        .indices => |ix| if (!(ix.first <= ix.last and ix.last < n)) return error.IndexOutOfRange,
    };
    if (d.len < n or e.len < n -| 1 or s.len < n) return error.SliceTooShort;
    if (wantz) try util.holds(z.len, 2 * n, n + 1, ldz);
    if (n == 0) return 0;
    const zm: Z(F) = .{ .z = z, .ld = ldz };
    if (n == 1) {
        const s0 = @abs(d[0]);
        const found = switch (range) {
            .values => |v| v.lo < s0 and v.hi >= s0,
            else => true,
        };
        if (found) s[0] = s0;
        if (wantz) {
            zm.at(1, 1).* = std.math.copysign(@as(F, 1), d[0]);
            zm.at(2, 1).* = 1;
        }
        return @intFromBool(found);
    }

    const abstol = 2 * std.math.floatMin(F);
    // `DLAMCH('P')` and `('E')`
    const ulp = std.math.floatEps(F);
    const eps = ulp / 2;
    const sqrt2 = @sqrt(@as(F, 2));
    const ortol = @sqrt(ulp);
    const tol = @max(10, @min(100, std.math.pow(F, eps, -0.125))) * eps;
    var smax: F = 0;
    for (d[0..n]) |x| smax = @max(smax, @abs(x));
    for (e[0 .. n - 1]) |x| smax = @max(smax, @abs(x));
    // `B`'s smallest singular value, estimated
    var smin = @abs(d[0]);
    if (smin != 0) {
        var mu = smin;
        for (1..n) |i| {
            mu = @abs(d[i]) * (mu / (mu + @abs(e[i - 1])));
            smin = @min(smin, mu);
            if (smin == 0) break;
        }
    }
    smin /= @sqrt(@as(F, @floatFromInt(n)));
    const thresh = tol * smin;
    for (0..n - 1) |i| {
        if (@abs(d[i]) <= thresh) d[i] = 0;
        if (@abs(e[i]) <= thresh) e[i] = 0;
    }
    if (@abs(d[n - 1]) <= thresh) d[n - 1] = 0;

    // `T_GK`'s diagonal and off-diagonal, `stevx`'s eigenvalues and its
    // vectors, its `ifail`
    const n2 = 2 * n;
    const buf = try allocator.alloc(F, 3 * n2 + n2 * n2);
    defer allocator.free(buf);
    const dtgk = buf[0..n2];
    const etgk = buf[n2 .. 2 * n2];
    const wtmp = buf[2 * n2 .. 3 * n2];
    const ztmp = buf[3 * n2 ..];
    const ifail = try allocator.alloc(usize, n2);
    defer allocator.free(ifail);

    var vltgk: F = 0;
    var vutgk: F = 0;
    // `RNGVX`: `T_GK`'s by index for `.all`, else its values in `(vltgk, vutgk]`
    const by_index = range == .all;
    switch (range) {
        .all => if (wantz) zm.zero(1, n2, 1, n + 1),
        .values => |v| {
            vltgk = -v.hi;
            vutgk = -v.lo;
            loadTgk(F, n, d, e, dtgk, etgk);
            const r = try values(allocator, io, F, .{ .values = .{ .lo = vltgk, .hi = vutgk } }, n2, dtgk, etgk, abstol, wtmp, ifail);
            if (r == 0) return 0;
            if (wantz) zm.zero(1, n2, 1, r);
        },
        .indices => |ix| {
            loadTgk(F, n, d, e, dtgk, etgk);
            _ = try values(allocator, io, F, .{ .indices = .{ .first = ix.first, .last = ix.first } }, n2, dtgk, etgk, abstol, wtmp, ifail);
            vltgk = wtmp[0] - fudge * smax * ulp * @as(F, @floatFromInt(n));
            loadTgk(F, n, d, e, dtgk, etgk);
            _ = try values(allocator, io, F, .{ .indices = .{ .first = ix.last, .last = ix.last } }, n2, dtgk, etgk, abstol, wtmp, ifail);
            vutgk = wtmp[0] + fudge * smax * ulp * @as(F, @floatFromInt(n));
            vutgk = @min(vutgk, 0);
            if (vltgk == vutgk) vltgk -= tol;
            if (wantz) zm.zero(1, n2, 1, ix.last - ix.first + 1);
        },
    }

    var ns: usize = 0;
    var nru: usize = 0;
    var nrv: usize = 0;
    var ntgk: usize = 0;
    var idbeg: usize = 1;
    var isbeg: usize = 1;
    var irowz: usize = 1;
    var icolz: usize = 1;
    var irowu: usize = 2;
    var irowv: usize = 1;
    var split = false;
    var sveq0 = false;
    @memset(s[0..n], 0);
    loadTgk(F, n, d, e, dtgk, etgk);
    etgk[n2 - 1] = 0;
    // `T_GK` splits where an `e` is zero, and within a split where a `d` is
    var ieptr: usize = 2;
    while (ieptr <= n2) : (ieptr += 2) {
        if (etgk[ieptr - 1] != 0) continue;
        var isplt = idbeg;
        const idend = ieptr - 1;
        var idptr = idbeg;
        while (idptr <= idend) : (idptr += 2) {
            if (etgk[idptr - 1] == 0) {
                if (idptr == idbeg) {
                    sveq0 = true;
                    if (idbeg == idend) {
                        nru = 1;
                        nrv = 1;
                    }
                } else if (idptr == idend) {
                    sveq0 = true;
                    nru = (idend - isplt) / 2 + 1;
                    nrv = nru;
                    if (isplt != idbeg) nru += 1;
                } else if (isplt == idbeg) {
                    nru = (idptr - idbeg) / 2;
                    nrv = nru + 1;
                } else {
                    nru = (idptr - isplt) / 2 + 1;
                    nrv = nru;
                }
            } else if (idptr == idend) {
                if (isplt == idbeg) {
                    nru = (idend - idbeg) / 2 + 1;
                    nrv = nru;
                } else {
                    nrv = (idend - isplt) / 2 + 1;
                    nru = nrv + 1;
                }
            }
            ntgk = nru + nrv;
            if (ntgk > 0) {
                const iltgk: usize = 1;
                var iutgk = ntgk / 2;
                if (by_index or vutgk == 0) {
                    if (sveq0 or smin < eps or ntgk % 2 > 0) iutgk += 1;
                }
                const sub: SpectrumRange(F) = if (by_index) .{ .indices = .{ .first = iltgk - 1, .last = iutgk - 1 } } else .{ .values = .{ .lo = vltgk, .hi = vutgk } };
                const r = tridiagonal.stevx(allocator, io, F, jobz, sub, ntgk, dtgk[isplt - 1 ..], etgk[isplt - 1 ..], abstol, wtmp, ztmp, ntgk, ifail) catch |err| switch (err) {
                    error.IntervalTooSmall, error.OutOfMemory => |x| return x,
                    // sized above
                    error.EmptyInterval, error.IndexOutOfRange, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
                };
                if (r.unconverged > 0 or r.values_unconverged or r.incomplete) return error.NoConvergence;
                var nsl = r.count;
                if (nsl > 0 and wantz) {
                    // the reference writes them at `Z(IROWZ, ICOLZ)`, within `n + 1` columns
                    for (0..@min(nsl, n + 2 - icolz)) |c| @memcpy(zm.col(irowz, icolz + c)[0..ntgk], ztmp[c * ntgk ..][0..ntgk]);
                    // `EMIN`: the largest of `T_GK`'s eigenvalues found
                    var emax = -std.math.floatMax(F);
                    for (wtmp[0..nsl]) |x| emax = @max(emax, x);
                    const emin = @abs(emax);
                    if (nsl > 1 and vutgk == 0 and ntgk % 2 == 0 and emin == 0 and !split) {
                        const a = zm.col(irowz, icolz + nsl - 2);
                        const b = zm.col(irowz, icolz + nsl - 1);
                        for (a[0..ntgk], b[0..ntgk]) |*x, *y| {
                            x.* += y.*;
                            y.* = 0;
                        }
                    }
                    // `u`'s and `v`'s halves to unit norm, reorthogonalized
                    // when far from it
                    for (0..@min(nsl, nru)) |i| try normalize(io, F, zm, irowu, icolz, i, nru, nru, 1, ortol, sqrt2);
                    // the reference's `DAXPY` takes `NRU` entries here
                    for (0..@min(nsl, nrv)) |i| try normalize(io, F, zm, irowv, icolz, i, nrv, nru, -1, ortol, sqrt2);
                    if (vutgk == 0 and idptr < idend and ntgk % 2 > 0) {
                        split = true;
                        const a = zm.col(irowz, n + 1);
                        const b = zm.col(irowz, ns + nsl);
                        for (a[0..ntgk], b[0..ntgk]) |*x, *y| {
                            x.* = y.*;
                            y.* = 0;
                        }
                    }
                }
                nsl = @min(nsl, nru);
                sveq0 = false;
                for (0..nsl) |i| s[isbeg - 1 + i] = @abs(wtmp[i]);
                isbeg += nsl;
                irowz += ntgk;
                icolz += nsl;
                irowu = irowz;
                irowv = irowz + 1;
                isplt = idptr + 1;
                ns += nsl;
                nru = 0;
                nrv = 0;
            }
            if (irowz < n2 and wantz) zm.zero(1, irowz - 1, icolz, icolz);
        }
        if (split and wantz) {
            const a = zm.col(idbeg, isbeg - 1);
            const b = zm.col(idbeg, n + 1);
            // rows `IDBEG:IDEND-NTGK+1`
            const len = if (idend + 2 >= ntgk + idbeg) idend + 2 - ntgk - idbeg else 0;
            for (a[0..len], b[0..len]) |*x, *y| {
                x.* += y.*;
                y.* = 0;
            }
        }
        irowv -= 1;
        irowu += 1;
        idbeg = ieptr + 1;
        sveq0 = false;
        split = false;
    }

    // descending: each pass moves the smallest left to the end
    for (1..ns) |i| {
        var k: usize = 1;
        var sm = s[0];
        for (2..ns + 2 - i) |j| if (s[j - 1] <= sm) {
            k = j;
            sm = s[j - 1];
        };
        const last = ns + 1 - i;
        if (k != last) {
            s[k - 1] = s[last - 1];
            s[last - 1] = sm;
            if (wantz) for (0..n2) |r| mem.swap(F, zm.at(r + 1, k), zm.at(r + 1, last));
        }
    }
    if (range == .indices) {
        const k = range.indices.last - range.indices.first + 1;
        if (k < ns) {
            @memset(s[k..ns], 0);
            if (wantz) zm.zero(1, n2, k + 1, ns);
            ns = k;
        }
    }
    // `u` then `v`, out of `T_GK`'s interleaving
    if (wantz) for (1..ns + 1) |i| {
        const c = zm.col(1, i);
        @memcpy(wtmp, c[0..n2]);
        const first: usize = if (lower) 0 else 1;
        for (0..n) |r| {
            c[r] = wtmp[2 * r + first];
            c[n + r] = wtmp[2 * r + 1 - first];
        }
    };
    return ns;
}

/// `z` with the reference's 1-based `Z(i, j)`.
fn Z(comptime F: type) type {
    return struct {
        z: []F,
        ld: usize,

        fn at(m: @This(), i: usize, j: usize) *F {
            return &m.z[(i - 1) + (j - 1) * m.ld];
        }

        /// Column `j` from row `i` on.
        fn col(m: @This(), i: usize, j: usize) []F {
            return m.z[(i - 1) + (j - 1) * m.ld ..];
        }

        /// Rows `r0..r1` of columns `c0..c1`, inclusive.
        fn zero(m: @This(), r0: usize, r1: usize, c0: usize, c1: usize) void {
            if (r1 < r0) return;
            for (c0..c1 + 1) |j| @memset(m.col(r0, j)[0 .. r1 - r0 + 1], 0);
        }
    };
}

/// `T_GK` from `d` and `e`: a zero diagonal, `d1, e1, d2, e2, ...` off it.
fn loadTgk(comptime F: type, n: usize, d: []const F, e: []const F, dtgk: []F, etgk: []F) void {
    @memset(dtgk, 0);
    for (0..n) |i| etgk[2 * i] = d[i];
    for (0..n - 1) |i| etgk[2 * i + 1] = e[i];
}

/// `stevx`'s eigenvalues alone, into `w`; returns their count.
fn values(allocator: Allocator, io: Io, comptime F: type, range: SpectrumRange(F), n2: usize, dtgk: []F, etgk: []F, abstol: F, w: []F, ifail: []usize) BdsvdxError!usize {
    var none: [1]F = undefined;
    const r = tridiagonal.stevx(allocator, io, F, .none, range, n2, dtgk, etgk, abstol, w, &none, 1, ifail) catch |err| switch (err) {
        error.IntervalTooSmall, error.OutOfMemory => |x| return x,
        error.EmptyInterval, error.IndexOutOfRange, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
    };
    return r.count;
}

/// Column `icolz + i`'s half from row `row`, every other row (`len` of
/// them), to unit norm times `sign`; reorthogonalized against the columns
/// before it when its norm was far from 1, as `dbdsvdx.f`, its `DAXPY`
/// over `axpy_len` entries.
fn normalize(io: Io, comptime F: type, zm: Z(F), row: usize, icolz: usize, i: usize, len: usize, axpy_len: usize, sign: F, ortol: F, sqrt2: F) BdsvdxError!void {
    const x = zm.col(row, icolz + i).ptr;
    var nrm = blas_calls.nrm2(io, F, len, x, 2);
    if (nrm == 0) return error.ZeroNormVector;
    try blas_calls.scal(io, F, len, sign / nrm, x, 2);
    if (nrm != 1 and @abs(nrm - ortol) * sqrt2 > 1) {
        for (0..i) |j| {
            const y = zm.col(row, icolz + j).ptr;
            const zjtji = -(try blas_calls.dot(io, F, false, len, y, 2, x, 2));
            try blas_calls.axpy(io, F, axpy_len, zjtji, y, 2, x, 2);
        }
        nrm = blas_calls.nrm2(io, F, len, x, 2);
        try blas_calls.scal(io, F, len, 1 / nrm, x, 2);
    }
}
