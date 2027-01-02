//! LU with partial pivoting and its solves: OpenBLAS v0.3.34-317's `getrf`
//! (`interface/lapack/getrf.c`, `zgetrf.c`, `lapack/getrf/getrf_single.c`,
//! `getrf_parallel.c`, `lapack/getf2/getf2_k.c`, `zgetf2_k.c`), `getrs`
//! (`lapack/getrs/getrs_single.c`, `zgetrs_single.c`) and `gesv`
//! (`interface/lapack/gesv.c`), Reference-LAPACK's `xGETRF2` semantics
//! (`lapack-netlib/SRC/zgetrf2.f`). `getrf` and `gesv` factor by
//! ReLAPACK's recursion by default (`algorithms.zig`, issue #1297).
//! Departures and threading: design.md's LAPACK section.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const portable = @import("../blas/portable.zig");
const threading = @import("../blas/threading/__root__.zig");
const driver = @import("../blas/blas3/driver/__root__.zig");
const triangular = @import("../blas/blas2/triangular.zig");
const level2 = @import("../blas/blas2/ops.zig");
const sym = @import("../blas/blas2/symmetric.zig");
const laswp = @import("../blas/ext/laswp/kernel.zig");
const math_scalar = @import("../../scalar.zig");
const Vtable = rstd.math.kernels.blas.Vtable;
const ops = @import("ops.zig");
const interface = @import("interface.zig");
const lapack_tri = @import("triangular.zig");
const accel = @import("../blas/apple_accel/__root__.zig");
const algorithms = @import("algorithms.zig");
const relapack = @import("relapack.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Trans = types.Trans;
const isComplex = types.isComplex;
const scalar = ops.scalar;
const isZero = ops.isZero;
const add = ops.add;
const sub = ops.sub;
const mul = ops.mul;
const Work = driver.Work;
const BlasLong = types.BlasLong;
const Float = types.Float;
const Algorithm = algorithms.Algorithm;

/// What `getrf` returns: a slice too short (`a`, or `ipiv` under
/// `min(m, n)`), a leading dimension too small, and the allocator's and
/// cancellation.
pub const GetrfError = interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `?GETRF`: `A = P L U` for the `m x n` `A`, in place: `L` unit lower
/// trapezoidal below the diagonal, `U` upper trapezoidal on and above it.
/// Row `k` was interchanged with row `ipiv[k]`, both 0-based (issue #398),
/// for the first `min(m, n)` entries of `ipiv`.
///
/// Returns the first `i` (0-based) whose `U(i, i)` is exactly zero, or null.
/// A singular `U` is a result, not an error (issue #313): the factorization
/// completes, as the reference's does, and the caller decides. A NaN pivot
/// is not zero: its column below fills with NaN.
pub fn getrf(allocator: Allocator, io: Io, comptime T: type, m: usize, n: usize, a: []T, lda: usize, ipiv: []usize) GetrfError!?usize {
    return getrfBy(algorithms.getrf, allocator, io, T, m, n, a, lda, ipiv);
}

/// `getrf`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn getrfWith(cache: *ScratchCache, io: Io, comptime T: type, m: usize, n: usize, a: []T, lda: usize, ipiv: []usize) GetrfError!?usize {
    return getrf(cache.allocator(), io, T, m, n, a, lda, ipiv);
}

/// `getrf` by `algorithm` (`algorithms.zig`): its tests take both.
pub fn getrfBy(comptime algorithm: Algorithm, allocator: Allocator, io: Io, comptime T: type, m: usize, n: usize, a: []T, lda: usize, ipiv: []usize) GetrfError!?usize {
    comptime ops.requireFloat(T, "getrf");
    try util.holds(a.len, m, n, lda);
    if (ipiv.len < @min(m, n)) return error.SliceTooShort;
    if (m == 0 or n == 0) return null;
    if (getrfAccel(T, m, n, a, lda, ipiv)) |k| return k;
    const want = interface.threads(.getrf, T, @as(u64, m) * n) orelse 1;
    return factorWith(algorithm, allocator, io, T, m, n, a.ptr, lda, ipiv.ptr, want);
}

/// `accel.getrf` (macOS on arm64; issue #840), `INFO` as `getrf`'s result,
/// or null where rstd runs it.
fn getrfAccel(comptime T: type, m: usize, n: usize, a: []T, lda: usize, ipiv: []usize) ??usize {
    const info = accel.getrf(T, @intCast(m), @intCast(n), a.ptr, @intCast(lda), ipiv[0..@min(m, n)]) orelse return null;
    // 1-based at its ABI
    return if (info == 0) @as(?usize, null) else @as(usize, @intCast(info - 1));
}

/// The factorization by `algorithm`, OpenBLAS's on up to `want` workers
/// (ReLAPACK's threads inside its `trsm` and `gemm`): the first zero pivot,
/// or null.
fn factorWith(comptime algorithm: Algorithm, allocator: Allocator, io: Io, comptime T: type, m: usize, n: usize, a: [*]T, lda: usize, ipiv: [*]usize, want: u32) driver.Error!?usize {
    if (algorithm == .relapack) return relapack.getrf(allocator, io, T, m, n, a, lda, ipiv);
    const vt = interface.table(T);
    const blk = driver.Blocking.of(T, vt);
    if (want > 1) return factorAhead(allocator, io, T, vt, blk, m, n, a, lda, ipiv, want);
    return factor(allocator, io, T, vt, blk.un, blk.q, m, n, a, lda, ipiv);
}

/// `getrf_single.c`'s block width for `min(m, n) = mn`: half of it rounded up
/// to `unroll_n`, at most `Q`; `getf2`'s at `getf2_cols` or less, or where
/// it would not shrink. Upstream stops at `2 * GEMM_UNROLL_N`, but rstd's
/// own tiles (`nr` 14 on Zen 5) left `getf2` panels 42 wide (issue #1449).
fn blockWidth(mn: usize, un: usize, q: usize) ?usize {
    const blocking = @min((mn / 2 + un - 1) / un * un, q);
    return if (blocking <= getf2_cols or blocking >= mn) null else blocking;
}

/// `2 * SGEMM_DEFAULT_UNROLL_N` of upstream's SKYLAKEX and COOPERLAKE
/// (`param.h`).
const getf2_cols = 8;

/// `getrf_single.c`: the first zero pivot's index, or null. Pivots are 0-based
/// from `a`'s first row. Blocks of `blockWidth`, each factored recursively.
pub fn factor(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, un: usize, q: usize, m: usize, n: usize, a: [*]T, lda: usize, ipiv: [*]usize) driver.Error!?usize {
    const mn = @min(m, n);
    const blocking = blockWidth(mn, un, q) orelse return getf2(allocator, T, vt, m, n, a, lda, ipiv);
    const one = scalar(T, 1);
    const minus = scalar(T, -1);
    var info: ?usize = null;
    var j: usize = 0;
    while (j < mn) : (j += blocking) {
        const jb = @min(mn - j, blocking);
        const d = a + j * (lda + 1);
        const k = try factor(allocator, io, T, vt, un, q, m - j, jb, d, lda, ipiv + j);
        info = interface.firstOf(info, k, j);
        for (ipiv[j..][0..jb]) |*p| p.* += j;
        const rest = n - j - jb;
        if (rest == 0) continue;
        // A12 := L11^-1 P A12; A22 -= A21 A12, never on the small-matrix
        // path, which `factorAhead`'s parts do not take
        const c = a + (j + jb) * lda;
        laswp.swapRows(T, rest, c, lda, j, jb, ipiv + j, false);
        try driver.trsm(allocator, io, T, vt, true, false, false, false, true, jb, rest, one, d, lda, c + j, lda, 1);
        if (m > j + jb) try driver.gemmBlocked(allocator, io, T, vt, m - j - jb, rest, jb, minus, d + jb, lda, c + j, lda, c + j + jb, lda);
    }
    swapBack(T, mn, blocking, a, lda, ipiv);
    return info;
}

/// The later interchanges, into each block's columns.
fn swapBack(comptime T: type, mn: usize, blocking: usize, a: [*]T, lda: usize, ipiv: [*]const usize) void {
    var j: usize = 0;
    while (j < mn) : (j += blocking) {
        const jb = @min(mn - j, blocking);
        laswp.swapRows(T, jb, a + j * lda, lda, j + jb, mn - (j + jb), ipiv + j + jb, false);
    }
}

/// `getrf_parallel.c` over `factor`'s blocks: the first block recursively,
/// then for each block its interchanges, `trsm` and `gemm` on the columns
/// right of it: the whole team the next block's columns first (issue #908),
/// then the caller factors that block (`GETRF_SINGLE`) on its share of the
/// workers (`panelCrew`, issue #888), while the others do the rest
/// (`inner_basic_thread`); with no columns past the next block, all update
/// and the next block recurses (`Step`). Every column gets `factor`'s kernel
/// calls, cut at whole `unroll_n` panels, so the bits are `factor`'s.
pub fn factorAhead(allocator: Allocator, io: Io, comptime T: type, vt: *const Vtable, blk: driver.Blocking, m: usize, n: usize, a: [*]T, lda: usize, ipiv: [*]usize, want: u32) driver.Error!?usize {
    const mn = @min(m, n);
    const blocking = blockWidth(mn, blk.un, blk.q) orelse return getf2(allocator, T, vt, m, n, a, lda, ipiv);
    var jb = @min(mn, blocking);
    var info = try factorAhead(allocator, io, T, vt, blk, m, jb, a, lda, ipiv, want);
    var j: usize = 0;
    while (j < mn) {
        for (ipiv[j..][0..jb]) |*p| p.* += j;
        const next = @min(mn - j - jb, blocking);
        if (n > j + jb) {
            var step: Step(T) = .{ .vt = vt, .blk = blk, .m = m, .a = a, .lda = lda, .ipiv = ipiv, .j = j, .jb = jb, .next = next, .allocator = allocator };
            const k = try step.run(io, n - j - jb, want);
            info = interface.firstOf(info, k, j + jb);
        }
        j += jb;
        jb = next;
    }
    swapBack(T, mn, blocking, a, lda, ipiv);
    return info;
}

/// One step of `factorAhead`: block `j` (`jb` wide) applied to the columns
/// right of it, and the next block (`next` wide) factored. With columns past
/// the next block's, part 0 is the next block's columns, rounded up to whole
/// `unroll_n` panels, updated first by every worker in chunks at panel edges
/// (a step of its own, `next` 0), so the panel's crew never waits idle on
/// the caller (issue #908); then the caller factors the block while the
/// other workers claim the rest, cut the same way, and the caller too once
/// its block is done. Without, every worker takes chunks
/// and the next block is factored after, by `factorAhead` (issue #839).
/// Each part has packing space of its own, allocated before any task starts.
fn Step(comptime T: type) type {
    return struct {
        const Self = @This();

        vt: *const Vtable,
        blk: driver.Blocking,
        m: usize,
        a: [*]T,
        lda: usize,
        ipiv: [*]usize,
        j: usize,
        jb: usize,
        next: usize,
        allocator: Allocator,
        /// Whether part 0 is the caller's lookahead.
        ahead: bool = true,
        /// Workers on the next block ahead, the caller's among them; the
        /// team's other workers take the chunks.
        panel_crew: u32 = 1,
        /// Part 0's width, the chunks of the rest, and where each part's
        /// packing space starts in `buf` (part `i + 1` is chunk `i`).
        w0: usize = 0,
        chunks: threading.Chunks = undefined,
        at: [threading.chunks_max + 2]usize = undefined,
        buf: [*]T = undefined,
        claimed: std.atomic.Value(usize) = .init(0),
        /// The next block's first zero pivot (relative), and the caller's
        /// allocation failure there.
        info: ?usize = null,
        failed: bool = false,
        /// Whether the whole team updated part 0 before this team started.
        pre: bool = false,

        pub fn run(s: *Self, io: Io, rest: usize, want: u32) driver.Error!?usize {
            const un = s.blk.un;
            const panel = (s.next + un - 1) / un * un;
            s.ahead = rest > panel;
            s.w0 = if (s.ahead) panel else 0;
            // ahead, the next block's share of the workers by its multiply-adds
            if (s.ahead and s.next > 0) s.panel_crew = panelCrew(want, s.m - s.j - s.jb, s.next, s.jb, rest - s.w0);
            // without the lookahead, one worker per `team_grain` of the update
            const crew = if (s.ahead) want - (s.panel_crew - 1) else threading.crew(T, want, threading.team_grain, threading.product(&.{ s.m - s.j, rest, s.jb }));
            if (s.ahead and s.w0 > 0 and want > 1) {
                // part 0 first on every worker, cut at panel edges, so the
                // panel's crew does not wait idle while the caller updates it
                var pre: Self = .{ .vt = s.vt, .blk = s.blk, .m = s.m, .a = s.a, .lda = s.lda, .ipiv = s.ipiv, .j = s.j, .jb = s.jb, .next = 0, .allocator = s.allocator };
                _ = try pre.run(io, s.w0, want);
                s.pre = true;
            }
            s.chunks = .init(rest - s.w0, if (s.ahead) crew - 1 else crew, .even, un);
            const parts = 1 + if (rest > s.w0) s.chunks.count else 0;
            var total: usize = 0;
            for (0..parts) |i| {
                s.at[i] = total;
                total += Work(T).up(s.space(s.width(i)));
            }
            {
                // freed before the next block recurses
                const buf = try s.allocator.alignedAlloc(T, .fromByteUnits(Work(T).alignment), @max(total, 1));
                defer s.allocator.free(buf);
                s.buf = buf.ptr;
                if (parts == 1) {
                    try s.work(io, 0, null);
                } else {
                    try threading.team(io, s, crew);
                }
            }
            if (s.failed) return error.OutOfMemory;
            if (!s.ahead and s.next > 0) {
                const off = s.j + s.jb;
                s.info = try factorAhead(s.allocator, io, T, s.vt, s.blk, s.m - off, s.next, s.a + off * (s.lda + 1), s.lda, s.ipiv + off, want);
            }
            return s.info;
        }

        /// Part `i`'s first column and width, from the first column right of
        /// block `j`.
        pub fn first(s: *const Self, i: usize) usize {
            return if (i == 0) 0 else s.w0 + s.chunks.get(i - 1).start;
        }

        pub fn width(s: *const Self, i: usize) usize {
            if (i == 0) return s.w0;
            const c = s.chunks.get(i - 1);
            return c.end - c.start;
        }

        /// Elements of packing space for `cols` columns: the `trsm`'s, then
        /// the `gemm`'s, one after the other.
        pub fn space(s: *const Self, cols: usize) usize {
            if (cols == 0) return 0;
            const t = Work(T).total(driver.triLens(s.blk, s.jb, cols, s.jb));
            const g = if (s.m > s.j + s.jb) Work(T).total(Work(T).lens(s.blk, s.m - s.j - s.jb, cols, s.jb, false)) else 0;
            return @max(t, g);
        }

        /// `team`'s plan: every worker that started takes part.
        pub fn plan(_: *Self, started: u32) u32 {
            return started;
        }

        /// Worker 0, the caller, does part 0 and, ahead, the next block, then
        /// claims chunks as the others do.
        pub fn work(s: *Self, io: Io, i: u32, lent: ?*threading.Lent) Io.Cancelable!void {
            _ = lent;
            if (i == 0) {
                if (!s.pre) s.update(0);
                if (s.ahead and s.next > 0) {
                    const off = s.j + s.jb;
                    const d = s.a + off * (s.lda + 1);
                    const k = if (s.panel_crew > 1)
                        factorAhead(s.allocator, io, T, s.vt, s.blk, s.m - off, s.next, d, s.lda, s.ipiv + off, s.panel_crew)
                    else
                        factor(s.allocator, io, T, s.vt, s.blk.un, s.blk.q, s.m - off, s.next, d, s.lda, s.ipiv + off);
                    s.info = k catch |e| switch (e) {
                        error.Canceled => return error.Canceled,
                        error.OutOfMemory => {
                            s.failed = true;
                            return;
                        },
                    };
                }
            }
            const count = if (s.chunks.bounds[s.chunks.count] > 0) s.chunks.count else 0;
            while (true) {
                try threading.checkCancel(io);
                const c = s.claimed.fetchAdd(1, .monotonic);
                if (c >= count) return;
                s.update(c + 1);
            }
        }

        /// `inner_basic_thread` on part `i`: block `j`'s interchanges, then
        /// `A12 := L11^-1 A12` and `A22 -= A21 A12` on its columns, with
        /// `factor`'s driver loops on the part's own packing space.
        pub fn update(s: *const Self, i: usize) void {
            const cols = s.width(i);
            if (cols == 0) return;
            const j = s.j;
            const jb = s.jb;
            const lda = s.lda;
            const d = s.a + j * (lda + 1);
            const b = s.a + (j + jb + s.first(i)) * lda;
            const base = s.buf + s.at[i];
            laswp.swapRows(T, cols, b, lda, j, jb, s.ipiv + j, false);
            const o: driver.Tri = .{ .left = true, .upper = false, .trans = false, .conj = false, .unit = true };
            driver.triDrive(T, s.vt, true, o, s.blk, jb, cols, d, lda, null, b + j, lda, Work(T).at(base, driver.triLens(s.blk, jb, cols, jb)), null);
            if (s.m <= j + jb) return;
            const rows = s.m - j - jb;
            const work_g = Work(T).at(base, Work(T).lens(s.blk, rows, cols, jb, false));
            driver.drive(T, s.vt, .{ .rows = .n, .cols = .n }, s.blk, rows, cols, jb, scalar(T, -1), .{ .p = d + jb, .ld = lda }, .{ .p = b + j, .ld = lda }, null, b + j + jb, lda, work_g);
        }
    };
}

/// Workers of `want` for the next block ahead (`rows x next`, LU's
/// `rows next² - next³ / 3` multiply-adds; the whole team updated its
/// columns before) against the other columns' update (`rows jb cols`): by
/// their shares of the multiply-adds, at least 1, leaving 1 for the update.
/// Any split gives `factor`'s bits.
fn panelCrew(want: u32, rows: usize, next: usize, jb: usize, cols: usize) u32 {
    if (want <= 2 or cols == 0) return 1;
    const r: f64 = @floatFromInt(rows);
    const nx: f64 = @floatFromInt(next);
    const b: f64 = @floatFromInt(jb);
    const panel = r * nx * nx - nx * nx * nx / 3;
    const update = r * b * @as(f64, @floatFromInt(cols));
    const w: f64 = @floatFromInt(want);
    const k: u32 = @intFromFloat(math_scalar.round(w * panel / (panel + update)));
    return std.math.clamp(k, 1, want - 1);
}

/// What `getrs` returns: a `trans` it does not take, a pivot that is not a
/// row of `A`, a slice too short or a leading dimension too small, and the
/// allocator's and cancellation.
pub const GetrsError = interface.TransError || interface.PivotError || interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `?GETRS`: solves `op(A) X = B` for the `n x nrhs` `X`, in place of `B`,
/// given `getrf`'s `P L U` of `A` and its `ipiv`. `trans` is `n`, `t`, `r`
/// (`conj(A)`) or `c` (`Aᴴ`); real `r` and `c` are `n` and `t`, as in the
/// level-3 routines, where the reference takes no `r`. No singularity check,
/// as in the reference. Every pivot must lie in `0..n - 1`, else
/// `error.PivotOutOfRange` before `B` is touched; the reference checks none.
pub fn getrs(allocator: Allocator, io: Io, comptime T: type, trans: Trans, n: usize, nrhs: usize, a: []const T, lda: usize, ipiv: []const usize, b: []T, ldb: usize) GetrsError!void {
    comptime ops.requireFloat(T, "getrs");
    try interface.takes(trans);
    try util.holds(a.len, n, n, lda);
    try util.holds(b.len, n, nrhs, ldb);
    try interface.pivotsIn(ipiv, n);
    if (n == 0 or nrhs == 0) return;
    if (try accel.getrs(allocator, T, trans, @intCast(n), @intCast(nrhs), a.ptr, @intCast(lda), ipiv[0..n], b.ptr, @intCast(ldb))) return;
    const want = interface.threads(.getrs, T, n) orelse 1;
    try solve(allocator, io, T, trans, n, nrhs, a.ptr, lda, ipiv.ptr, b.ptr, ldb, want);
}

/// `getrs`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn getrsWith(cache: *ScratchCache, io: Io, comptime T: type, trans: Trans, n: usize, nrhs: usize, a: []const T, lda: usize, ipiv: []const usize, b: []T, ldb: usize) GetrsError!void {
    return getrs(cache.allocator(), io, T, trans, n, nrhs, a, lda, ipiv, b, ldb);
}

/// `getrs_single.c`, `zgetrs_single.c`, the `trsm`s on up to `want` workers
/// (`getrs_parallel.c`).
pub fn solve(allocator: Allocator, io: Io, comptime T: type, trans: Trans, m: usize, r: usize, a: [*]const T, la: usize, ipiv: [*]const usize, b: [*]T, lb: usize, want: u32) driver.Error!void {
    const vt = interface.table(T);
    const t = trans.transposed();
    // `L Y = P B`, then `U X = Y`; transposed `op(U) Y = B`, then
    // `op(L) Z = Y` and `X = Pᵀ Z`: the first solve is upper when transposed,
    // and `L` is the unit one
    if (!t) laswp.swapRows(T, r, b, lb, 0, m, ipiv, false);
    for ([_]bool{ t, !t }) |upper| {
        if (!isComplex(T) and r == 1) {
            try triangular.trsvTable(allocator, io, T, vt, if (upper) .u else .l, trans, if (upper) .n else .u, m, a, la, b);
        } else {
            try driver.trsm(allocator, io, T, vt, true, upper, t, trans.conjA(), !upper, m, r, scalar(T, 1), a, la, b, lb, want);
        }
    }
    if (t) laswp.swapRows(T, r, b, lb, 0, m, ipiv, true);
}

/// What `gesv` returns: `Singular` when `U` has a zero on its diagonal, a
/// slice too short or a leading dimension too small, and the allocator's
/// and cancellation.
pub const GesvError = interface.SingularError || interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `?GESV`: solves `A X = B` for the `n x nrhs` `X`, in place of `B`, by
/// `getrf` (into `A` and `ipiv`) and `getrs`. When some `U(i, i)` is
/// exactly zero, returns `error.Singular`, the factorization complete and
/// `B` untouched; `getrf` on its own reports which `i`.
pub fn gesv(allocator: Allocator, io: Io, comptime T: type, n: usize, nrhs: usize, a: []T, lda: usize, ipiv: []usize, b: []T, ldb: usize) GesvError!void {
    comptime ops.requireFloat(T, "gesv");
    try util.holds(a.len, n, n, lda);
    try util.holds(b.len, n, nrhs, ldb);
    if (ipiv.len < n) return error.SliceTooShort;
    if (n == 0) return;
    const want = interface.threads(.gesv, T, @as(u64, n) * n) orelse 1;
    if (getrfAccel(T, n, n, a, lda, ipiv)) |k| {
        if (k != null) return error.Singular;
        if (nrhs == 0) return;
        if (try accel.getrs(allocator, T, .n, @intCast(n), @intCast(nrhs), a.ptr, @intCast(lda), ipiv[0..n], b.ptr, @intCast(ldb))) return;
        return solve(allocator, io, T, .n, n, nrhs, a.ptr, lda, ipiv.ptr, b.ptr, ldb, want);
    }
    if (try factorWith(algorithms.getrf, allocator, io, T, n, n, a.ptr, lda, ipiv.ptr, want) != null) return error.Singular;
    if (nrhs == 0) return;
    try solve(allocator, io, T, .n, n, nrhs, a.ptr, lda, ipiv.ptr, b.ptr, ldb, want);
}

/// `gesv`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn gesvWith(cache: *ScratchCache, io: Io, comptime T: type, n: usize, nrhs: usize, a: []T, lda: usize, ipiv: []usize, b: []T, ldb: usize) GesvError!void {
    return gesv(cache.allocator(), io, T, n, nrhs, a, lda, ipiv, b, ldb);
}

/// What `getri` returns: `Singular` when `U` has a zero on its diagonal, a
/// pivot that is not a row of `A`, a slice too short or a leading dimension
/// too small, and the allocator's and cancellation.
pub const GetriError = interface.SingularError || interface.PivotError || interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `?GETRI`: `A⁻¹` in place of `getrf`'s `P L U` of `A` and its `ipiv`, by
/// faer's `lu/partial_pivoting/inverse.rs` (faer v0.24.4,
/// <https://codeberg.org/sarah-quinones/faer>, MIT): `U⁻¹` and `L⁻¹` in
/// place (`trtri`), `U⁻¹ L⁻¹` by `trmm` over a copy of `L⁻¹`, then the
/// columns swapped back, last pivot first (`dgetri.f`'s order). A zero on
/// `U`'s diagonal returns `error.Singular` before `A` is touched. Every
/// pivot must lie in `0..n - 1`, as `getrs` checks.
pub fn getri(allocator: Allocator, io: Io, comptime T: type, n: usize, a: []T, lda: usize, ipiv: []const usize) GetriError!void {
    comptime ops.requireFloat(T, "getri");
    try util.holds(a.len, n, n, lda);
    try interface.pivotsIn(ipiv, n);
    if (n == 0) return;
    const m = n;
    const la = lda;
    // `U` first: its singularity check leaves `A` as `getrf` left it
    for ([_]types.Uplo{ .u, .l }) |uplo| {
        lapack_tri.trtri(allocator, io, T, uplo, if (uplo == .u) .n else .u, n, a, lda) catch |e| switch (e) {
            error.Singular, error.OutOfMemory, error.Canceled => |x| return x,
            // the arguments are checked above
            error.UnsupportedUplo, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
        };
    }
    const w = try allocator.alloc(T, m * m);
    defer allocator.free(w);
    for (0..m) |j| for (0..m) |i| {
        w[i + j * m] = if (i > j) a[i + j * la] else scalar(T, if (i == j) 1 else 0);
    };
    const vt = interface.table(T);
    const want = interface.threads(.trtri, T, m) orelse 1;
    try driver.trmm(allocator, io, T, vt, true, true, false, false, false, m, m, scalar(T, 1), a.ptr, la, w.ptr, m, want);
    for (0..m) |j| @memcpy(a[j * la ..][0..m], w[j * m ..][0..m]);
    var j = m - 1;
    while (j > 0) {
        j -= 1;
        const p = ipiv[j];
        if (p != j) for (0..m) |i| mem.swap(T, &a[i + j * la], &a[i + p * la]);
    }
}

/// `getri`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn getriWith(cache: *ScratchCache, io: Io, comptime T: type, n: usize, a: []T, lda: usize, ipiv: []const usize) GetriError!void {
    return getri(cache.allocator(), io, T, n, a, lda, ipiv);
}

/// `getf2_k.c`, `zgetf2_k.c`: left-looking, a column at a time. Column `j`
/// takes the earlier interchanges, then `U(:j, j)` by forward substitution
/// (`DOTU_K`), then `A(j:, j) -= L(j:, :j) U(:j, j)` (`GEMV_N`), its pivot,
/// and `L(j + 1:, j)`. f32 keeps plain loops, faster than its kernels here
/// on Zen 5 (issue #1449).
pub fn getf2(allocator: Allocator, comptime T: type, vt: *const Vtable, m: usize, n: usize, a: [*]T, lda: usize, ipiv: [*]usize) Allocator.Error!?usize {
    const loops = T == f32;
    const iamax = portable.kernel(T, vt, .iamax_k);
    const k: level2.Ops(T) = .{ .vt = vt };
    var stack: [util.stack_bytes]u8 align(64) = undefined;
    const sc = try util.Scratch(Float(T), 64, 64).init(allocator, &stack, if (loops) 0 else sym.gemvLen(Float(T), if (comptime isComplex(T)) 2 else 1, m, n));
    defer sc.deinit(allocator);
    const ld: BlasLong = @intCast(lda);
    var info: ?usize = null;
    for (0..n) |j| {
        const b = a + j * lda;
        const len = @min(j, m);
        for (0..len) |i| {
            const ip = ipiv[i];
            if (ip != i) mem.swap(T, &b[i], &b[ip]);
        }
        if (loops) {
            for (1..@max(1, len)) |i| {
                var s = scalar(T, 0);
                for (0..i) |c| s = add(T, s, mul(T, a[i + c * lda], b[c]));
                b[i] = sub(T, b[i], s);
            }
            if (j >= m) continue;
            for (0..j) |c| {
                const x = b[c];
                const l = a + c * lda;
                for (j..m) |i| b[i] = sub(T, b[i], mul(T, l[i], x));
            }
        } else {
            for (1..@max(1, len)) |i| b[i] = sub(T, b[i], dotu(T, vt, i, a + i, ld, b));
            if (j >= m) continue;
            k.gemvKAs(comptime portable.gemvOp(.n), level2.chunkBetween(@intCast(m - j), @intCast(j)), @intCast(m - j), @intCast(j), scalar(T, -1), a + j, ld, b, 1, b + j, 1, sc.ptr);
        }
        const p = j + @as(usize, @intCast(iamax(@intCast(m - j), @ptrCast(b + j), 1))) - 1;
        ipiv[j] = p;
        const piv = b[p];
        if (isZero(T, piv)) {
            if (info == null) info = j;
            continue;
        }
        if (p != j) for (0..j + 1) |c| mem.swap(T, &a[j + c * lda], &a[p + c * lda]);
        ops.scaleBelow(T, b[j + 1 .. m], piv);
    }
    return info;
}

/// `DOTU_K` of `x` at stride `incx` and the unit-stride `y`, `n` long.
fn dotu(comptime T: type, vt: *const Vtable, n: usize, x: [*]T, incx: BlasLong, y: [*]T) T {
    const len: BlasLong = @intCast(n);
    if (comptime isComplex(T)) {
        const c = types.complexOf(portable.kernel(T, vt, .dotu_k)(len, util.raw(T, x), incx, util.raw(T, y), 1));
        return .init(c.re, c.im);
    }
    return portable.kernel(T, vt, .dot_k)(len, x, incx, y, 1);
}
