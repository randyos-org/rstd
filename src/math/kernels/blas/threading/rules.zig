//! The thresholds (`threading.zig`): each routine family's rule, OpenBLAS's.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const coretypes = @import("../cpu/coretypes.zig");
const osinfo = @import("../cpu/osinfo.zig");

const chunks_max = @import("chunks.zig").chunks_max;

/// OpenBLAS's `GEMM_MULTITHREAD_THRESHOLD` default.
const mt = 4;

/// A routine family, as OpenBLAS thresholds it, with the `work` its rule reads.
/// OpenBLAS runs a zero-stride level-1 call serially; so must the routine.
pub const Family = enum {
    /// `axpy`, `axpby`: `n`.
    axpy,
    /// `scal`: `n`.
    scal,
    /// `swap`: `n`.
    swap,
    /// `copy`: `n`.
    copy,
    /// `rot`, `rotm`: `n`.
    rot,
    /// `dot`, `dotc` and the mixed dots: `n`.
    dot,
    /// `asum`, `sum`: `n`.
    asum,
    /// `index`, `extreme`: `n`.
    index,
    /// `gemv` without a transpose: `m * n`.
    gemv,
    /// `gemv` with `A` transposed: `m * n`; `gemv`'s rule but where a core
    /// splits them (`vortexm4`).
    gemv_t,
    /// `gbmv`: `m * n`.
    gbmv,
    /// `sbmv`, `hbmv`: `n * n`, as `gbmv` for `kl = ku = k`.
    sbmv,
    /// `ger`: `m * n`.
    ger,
    /// `symv`, `spmv`, `hpmv`: `n`.
    symv,
    /// `hemv`: `n`.
    hemv,
    /// `trmv`: `n`.
    trmv,
    /// `tbmv`: `n`.
    tbmv,
    /// `tpmv`: `n`.
    tpmv,
    /// `syr`, `spr`, `syr2`, `spr2`, real and complex symmetric: `n`.
    syr,
    /// `her`, `hpr`, `her2`, `hpr2`: `n`.
    her,
    /// `gemm`: `m * n * k`.
    gemm,
    /// `gemmt`: `(m + 1) * m * k`.
    gemmt,
    /// `syrk`, `herk`: `(n + 1) * n * k`.
    syrk,
    /// `syr2k`, `her2k`: `n * k`.
    syr2k,
    /// `symm`: `2 * m * m * n`.
    symm,
    /// `trsm`: `m * n`.
    trsm,
    /// `omatcopy`, real: `rows * cols`.
    omatcopy,
};

/// Work below `below` takes at most `max` workers.
pub const Tier = struct { below: u64, max: u32 };

/// Work up to `x` takes at most `max` workers.
fn upTo(x: u64, max: u32) Tier {
    return .{ .below = x + 1, .max = max };
}

/// A memory-bound call's cap: touching more than the last-level cache
/// (`work * bytes_per_unit` past `Config.l3_bytes`), it runs at most `max`
/// workers, as more only contend for memory.
pub const Memory = struct { bytes_per_unit: u64, max: u32 };

/// A family's threshold for one element type and core.
pub const Rule = struct {
    /// The most work run serially, as one chunk.
    serial_max: u64,
    /// Past the tiers, at most `work / serial_max` workers rather than any.
    per_unit: bool = false,
    /// Caps above `serial_max`, by ascending `below`.
    tiers: []const Tier = &.{},
    /// Units a chunk past `serial_max`; 0 for `serial_max`.
    chunk: u64 = 0,
    /// The most workers at any size.
    max: u32 = std.math.maxInt(u32),
    /// Fewer workers than this run the call as one.
    min: u32 = 0,
    /// The cap once a call outgrows the last-level cache.
    memory: ?Memory = null,

    /// `memory.max` once `work` outgrows an `l3_bytes` cache (0 unknown), else
    /// no cap.
    pub fn memoryMax(r: Rule, work: u64, l3_bytes: u64) u32 {
        const m = r.memory orelse return std.math.maxInt(u32);
        if (l3_bytes == 0 or work *| m.bytes_per_unit <= l3_bytes) return std.math.maxInt(u32);
        return m.max;
    }

    /// The most workers `work` justifies.
    pub fn sizeMax(r: Rule, work: u64) u32 {
        if (work <= r.serial_max) return 1;
        for (r.tiers) |t| if (work < t.below) return @min(t.max, r.max);
        if (!r.per_unit) return r.max;
        return @min(r.max, std.math.cast(u32, work / @max(r.serial_max, 1)) orelse std.math.maxInt(u32));
    }

    /// One chunk up to `serial_max`; above, chunks of about `chunk` (else
    /// `serial_max`), at most `chunks_max`.
    pub fn chunkCount(r: Rule, work: u64) usize {
        if (work <= r.serial_max) return 1;
        const per = @max(if (r.chunk != 0) r.chunk else r.serial_max, 1);
        return @intCast(@min(work / per + @intFromBool(work % per != 0), chunks_max));
    }
};

/// rstd's own level-2 thresholds on `haswell` (Coffee Lake, the Intel Mac), a
/// worker per call from each order up: where a second one paid in the bench's
/// `l2thread` runs (issue #845), against OpenBLAS's 50 to 100, below which
/// rstd's pool costs more than the call. The complex symmetric `syr` keeps
/// OpenBLAS's, untimed.
/// `tbmv` pays later than `tpmv`, its columns `k + 1` long: from n = 1024 at
/// `k = 32` (1536 `s`), 768 at 128, 1536 at 8 (issue #854); chunked as
/// `tpmv`.
fn haswellLevel2(comptime family: Family, comptime T: type, core: anytype) ?Rule {
    if (!isX86(core, .haswell)) return null;
    const complex = comptime types.isComplex(T);
    const F = types.Float(T);
    return switch (family) {
        .syr => if (complex) null else .{ .serial_max = 511 },
        .tpmv => .{ .serial_max = 511 },
        .tbmv => .{ .serial_max = if (!complex and F == f32) 1535 else 1023, .chunk = 511 },
        .her => .{ .serial_max = 255 },
        .trmv => .{ .serial_max = if (!complex) 511 else if (F == f32) 383 else 255 },
        else => null,
    };
}

/// rstd's own level-2 thresholds on `vortexm4` (the M6), as `haswellLevel2`:
/// where 12 workers paid over one in the bench's `l2thread` runs (issue
/// #853), against OpenBLAS's 50 to 200, from which they ran down to 0.07
/// times one. Complex `tpmv` keeps OpenBLAS's 2 workers below 500, as timed;
/// `symv` keeps OpenBLAS's, as the fused tridiagonalization plans by it too
/// (#885), and so does the complex symmetric `syr`.
/// `tbmv` paid only from 1536 (`z`); `s`, `d` and `c` lost to 2048.
/// `sbmv` and `hbmv` at `k = 32` paid from 1024 `c` and 512 `z`; real lost
/// to n = 2560 and paid at 3072, so serial below that (issue #881); past
/// those chunked as `gbmv`.
fn vortexm4Level2(comptime family: Family, comptime T: type, core: anytype) ?Rule {
    if (!is(core, .vortexm4)) return null;
    const complex = comptime types.isComplex(T);
    const F = types.Float(T);
    const two = comptime &[_]Tier{.{ .below = 500, .max = 2 }};
    return switch (family) {
        .syr => if (complex) null else .{ .serial_max = 767 },
        .her => .{ .serial_max = if (F == f32) 383 else 255 },
        .trmv => .{ .serial_max = if (complex) (if (F == f32) 383 else 255) else if (F == f32) 1023 else 511 },
        .tpmv => if (complex) .{ .serial_max = 383, .tiers = two } else .{ .serial_max = if (F == f32) 1023 else 767 },
        .tbmv => .{ .serial_max = if (complex and F == f64) 1535 else 2047 },
        .sbmv => .{ .serial_max = if (!complex) 3071 * 3071 else if (F == f32) 1023 * 1023 else 511 * 511, .chunk = if (complex) 124999 else 249999 },
        // `interface/gemv.c`'s `get_gemv_optimal_nthreads_vortexm4` (clang
        // builds); `serialFloor` reads only `serial_max`, at comptime
        .gemv => if (complex) null else .{ .serial_max = (8 << 20) / @sizeOf(F), .max = if (@inComptime()) std.math.maxInt(u32) else smeUnits() },
        // past it at least 6 workers, on `t.zig`'s NEON path, which streamed
        // faster than the one SME unit from 6 and slower at 2 (issue #1050)
        .gemv_t => if (complex) null else .{ .serial_max = (8 << 20) / @sizeOf(F), .min = 6 },
        else => null,
    };
}

/// 0 unknown, else the count.
var sme_units: std.atomic.Value(u32) = .init(0);

/// `num_cpu_avail(3)`'s cap on `vortexm4` (`common_thread.h`'s
/// `sme_level3_threads`): an SME unit per cluster of the fastest cores on
/// Apple's systems, asked of the OS once; no cap elsewhere.
fn smeUnits() u32 {
    const known = sme_units.load(.monotonic);
    if (known != 0) return known;
    var u: u32 = std.math.maxInt(u32);
    if (osinfo.sysctlInt("hw.perflevel0.physicalcpu")) |cpus| {
        const per = osinfo.sysctlInt("hw.perflevel0.cpusperl2") orelse 0;
        u = if (per > 0 and cpus / per > 1) @intCast(cpus / per) else 1;
    }
    sme_units.store(u, .monotonic);
    return u;
}

/// rstd's own level-2 thresholds on `zen` (Zen 3, 16 threads), as
/// `haswellLevel2`: where 16 workers paid over one in the bench's `l2thread`
/// runs on mains (issue #853), against OpenBLAS's 50 to 200, from which they
/// ran down to 0.05 times one. Each family takes its members' worst. `symv`
/// and `hemv` keep OpenBLAS's, as the fused tridiagonalization plans by them
/// too (#885), and so does the complex symmetric `syr`. `tbmv` lost to 2048
/// (0.42 to 0.62 there), complex double `trmv` too (1.00), real `f64` `sbmv`
/// too; the bench stops at 2048.
fn zenLevel2(comptime family: Family, comptime T: type, core: anytype) ?Rule {
    if (!isX86(core, .zen)) return null;
    const complex = comptime types.isComplex(T);
    const F = types.Float(T);
    const single = F == f32;
    return switch (family) {
        .syr => if (complex) null else .{ .serial_max = if (single) 1535 else 1023 },
        .her => .{ .serial_max = if (single) 767 else 511 },
        .trmv => .{ .serial_max = if (complex) (if (single) 1535 else 2047) else if (single) 1535 else 1023 },
        .tpmv => .{ .serial_max = if (complex) (if (single) 1023 else 767) else if (single) 1535 else 1023 },
        .tbmv => .{ .serial_max = 2047 },
        .sbmv => .{ .serial_max = if (!complex and single) 1535 * 1535 else 2047 * 2047, .chunk = if (complex) 124999 else 249999 },
        else => null,
    };
}

/// rstd's own level-2 thresholds on `cooperlake` (Zen 5 here, 16 cores; Zen
/// 4 and 6 land on it too), as `zenLevel2`: where 16 workers paid at least
/// 1.05 times one in both of two `l2thread` runs (issue #1746), against
/// OpenBLAS's 50 to 500, below which two workers ran 0.6 to 0.9 times one;
/// `syr` from a second pass with these rules.
/// `tbmv` never paid reliably to 2048. `sbmv`, `symv` and `hemv` keep
/// OpenBLAS's, as `zenLevel2`'s do, and so does the complex symmetric `syr`.
fn cooperlakeLevel2(comptime family: Family, comptime T: type, core: anytype) ?Rule {
    if (!isX86(core, .cooperlake)) return null;
    const complex = comptime types.isComplex(T);
    const single = types.Float(T) == f32;
    return switch (family) {
        .syr => if (complex) null else .{ .serial_max = if (single) 383 else 127 },
        .her => .{ .serial_max = 127 },
        .trmv => .{ .serial_max = if (!complex and single) 191 else 127 },
        .tpmv => .{ .serial_max = if (complex) 127 else if (single) 767 else 383 },
        .tbmv => .{ .serial_max = 2047 },
        else => null,
    };
}

/// rstd's own `axpy` and `dot` split on `vortexm4` (the M6: 6 fast cores, 6
/// efficiency ones): 5000-element chunks, at most 2 workers to 20000, 4 to
/// 40000 and 6 to 70000, so a slow core never holds a large share. At 12
/// threads 1.3 to 1.9 times the generic rule (a chunk and a worker each 10000)
/// at n = 65536; 0.84 to 0.99 for real `f64` and complex `f32` at 32768 and
/// real `f32` at 131072 (issue #728).
fn vortexm4Level1(comptime family: Family, core: anytype) ?Rule {
    if (!is(core, .vortexm4)) return null;
    return switch (family) {
        .axpy, .dot => .{ .serial_max = 10000, .chunk = 5000, .tiers = comptime &.{ upTo(20000, 2), upTo(40000, 4), upTo(70000, 6) } },
        else => null,
    };
}

/// Real `asum` and `sum` on `haswell` (the Intel Mac): a worker per 25000
/// elements from 50000, against `dasum.c`'s serial 100000. Two workers took
/// 0.47 to 0.66 of one at 50000, four 0.26 to 0.37 at 100000 (issue #123).
fn haswellLevel1(comptime family: Family, comptime T: type, core: anytype) ?Rule {
    if (comptime types.isComplex(T)) return null;
    if (!isX86(core, .haswell)) return null;
    return switch (family) {
        .asum => .{ .serial_max = 25000, .per_unit = true },
        else => null,
    };
}

/// Level 1's caps past the last-level cache on `zen` (Zen 3, 16 MB L3, 16
/// threads), where every worker count paid within it: 2 to 4 times one
/// thread at 8. Past it, the speed of 2, 4 and 8 workers over one: `axpy`
/// and `copy` 1.01 to 1.24, 0.93 to 1.20 and 0.90 to 1.19; `scal` 1.06 to
/// 1.22 at 2, 0.84 to 1.13 at 4; `swap` 0.86 to 1.21 at 2, 0.76 to 1.03 at
/// 4; `rot` 0.80 to 1.09 at 2, 0.58 to 0.83 at 4. `sum` and `asum` took 0.42
/// to 0.64 of one thread's time at 4, up to 0.84 at 8; `dot` 0.50 to 0.88 at
/// 4, up to 1.16 at 8 (issue #123).
fn zenMemory(comptime family: Family, comptime T: type, core: anytype) ?Memory {
    if (!isX86(core, .zen)) return null;
    const s: u64 = @sizeOf(T);
    return switch (family) {
        .axpy, .copy, .swap => .{ .bytes_per_unit = 2 * s, .max = 2 },
        .scal => .{ .bytes_per_unit = s, .max = 2 },
        .rot => .{ .bytes_per_unit = 2 * s, .max = 1 },
        .dot => .{ .bytes_per_unit = 2 * s, .max = 4 },
        .asum => .{ .bytes_per_unit = s, .max = 4 },
        else => null,
    };
}

/// `family`'s rule for `T` on `core` (`blas.coreType()`; any architecture's
/// core enum, or null for none): OpenBLAS's
/// interface or kernel thresholds, with its per-core overrides as a
/// `DYNAMIC_ARCH` build applies them, and rstd's own (`zenMemory` and the
/// like).
pub fn rule(comptime family: Family, comptime T: type, core: anytype) Rule {
    var r = threshold(family, T, core);
    if (zenMemory(family, T, core)) |m| r.memory = m;
    return r;
}

fn threshold(comptime family: Family, comptime T: type, core: anytype) Rule {
    if (haswellLevel2(family, T, core)) |r| return r;
    if (vortexm4Level2(family, T, core)) |r| return r;
    if (zenLevel2(family, T, core)) |r| return r;
    if (cooperlakeLevel2(family, T, core)) |r| return r;
    if (vortexm4Level1(family, core)) |r| return r;
    if (haswellLevel1(family, T, core)) |r| return r;
    const complex = comptime types.isComplex(T);
    const F = types.Float(T);
    const s: u64 = @sizeOf(F);
    return switch (family) {
        .axpy => .{ .serial_max = 10000 },
        .scal => .{ .serial_max = 1048576 },
        .swap => .{ .serial_max = @as(u64, if (complex) 1048576 else 2097152) * mt / s - 1 },
        // `kernel/arm64/copy_thunderx2t99.c`: `n <= 10000`
        .copy => .{ .serial_max = 10000 },
        .rot => .{ .serial_max = 100000 },
        .dot => (if (complex) null else dotCore(F, core)) orelse .{ .serial_max = 10000 },
        .asum => asumCore(core) orelse .{ .serial_max = if (complex) 10000 else 100000, .per_unit = true },
        // `kernel/arm64/iamax_thunderx2t99.c`, `izamax_thunderx2t99.c`: `n <= 10000`
        .index => .{ .serial_max = 10000 },
        .gemv, .gemv_t => if (complex) .{ .serial_max = 1024 * mt - 1 } else gemvCore(F, core) orelse .{ .serial_max = 115200 * mt - 1 },
        // `gbmv.c`, `zgbmv.c`: `m * n < 250000` (125000 complex); their `kl + ku < 15` is the interface's
        // (`sbmv.c`, `zsbmv.c`, `zhbmv.c` thread every call)
        .gbmv, .sbmv => .{ .serial_max = if (complex) 124999 else 249999 },
        .ger => if (complex) .{ .serial_max = 36 * s * s * mt } else .{ .serial_max = 2048 * mt, .tiers = comptime &.{upTo(20480 * mt, 3)} },
        // `ztrmv`'s `n*n > 36*s*s*4` and `n*n < 64*s*s*4`, as bounds on `n`
        .trmv => if (complex) .{ .serial_max = 12 * s, .tiers = comptime &.{.{ .below = 16 * s, .max = 2 }} } else .{ .serial_max = 49, .tiers = comptime &.{.{ .below = 500, .max = 2 }} },
        // `syr.c`, `spr.c`, `syr2.c`, `spr2.c`, `zsyr.c`, `zspr.c`: `n < 50`, `n < 500`
        .syr => .{ .serial_max = 49, .tiers = comptime &.{.{ .below = 500, .max = 2 }} },
        // `zher.c`, `zhpr.c`, `zher2.c`, `zhpr2.c`: `n < 100`
        .her => .{ .serial_max = 99 },
        // `symv.c`: `n < 200`; `zsymv.c`, `zhpmv.c`: `n < 50`, `n < 500`
        .symv => if (complex) .{ .serial_max = 49, .tiers = comptime &.{.{ .below = 500, .max = 2 }} } else .{ .serial_max = 199 },
        // `zhemv.c`: `n < MULTI_THREAD_MINIMAL`, 362, then every thread; chunks
        // of `zsymv.c`'s 50 columns, not 361, which ran 2 or 3 workers (#706)
        .hemv => .{ .serial_max = 361, .chunk = 50 },
        // `tbmv.c`, `tpmv.c`, `ztbmv.c`, `ztpmv.c`: `n < 50`, `n < 500`
        .tbmv, .tpmv => .{ .serial_max = 49, .tiers = comptime &.{.{ .below = 500, .max = 2 }} },
        .gemm => (if (complex) null else gemmCore(F, core)) orelse .{ .serial_max = @as(u64, if (complex) 8192 else 65536) * mt, .per_unit = true },
        // `gemmt.c`: `(m + 1) * m * k <= SMP_THRESHOLD_MIN * GEMM_MULTITHREAD_THRESHOLD`
        .gemmt => .{ .serial_max = @as(u64, if (complex) 8192 else 65536) * mt },
        .syrk => .{ .serial_max = @as(u64, if (complex) 14824 else 109944) * mt },
        // `syr2k.c`: `n * k < 1000`
        .syr2k => .{ .serial_max = 999 },
        .symm => .{ .serial_max = @as(u64, if (complex) 8192 else 65536) * mt },
        .trsm => .{ .serial_max = @as(u64, if (complex) 128 else 256) * mt - 1 },
        // `omatcopy.c`: `rows * cols < 65536 * GEMM_MULTITHREAD_THRESHOLD`
        .omatcopy => .{ .serial_max = 65536 * mt - 1 },
    };
}

/// Whether `core` (`rule`'s) is arm64's `c`.
fn is(core: anytype, comptime c: coretypes.Arm64CoreType) bool {
    const C = @TypeOf(core);
    if (C == coretypes.Arm64CoreType) return core == c;
    if (C == ?coretypes.Arm64CoreType) return if (core) |k| k == c else false;
    return false;
}

/// Whether `core` (`rule`'s) is the x86_64 core `c`.
fn isX86(core: anytype, comptime c: coretypes.X86CoreType) bool {
    const C = @TypeOf(core);
    if (C == coretypes.X86CoreType) return core == c;
    if (C == ?coretypes.X86CoreType) return if (core) |k| k == c else false;
    return false;
}

/// The arm64 cores whose `KERNEL.<core>` takes `?asum_thunderx2t99.c`.
const thunder_asum = [_]coretypes.Arm64CoreType{ .thunderx2t99, .neoversen1, .neoversev1, .neoversev2, .neoversen2, .thunderx3t110, .armv8sve, .a64fx, .armv9sme, .vortex, .vortexm4, .cortexa510, .cortexa710, .cortexx2, .ampere1 };

/// `kernel/arm64/?asum_thunderx2t99.c`: past `n <= 10000`, every thread
/// (issue #728); `?sum_thunderx2t99.c`, on `neoversen1`, `vortex`,
/// `vortexm4` and `ampere1`, alike. Elsewhere `kernel/x86_64/dasum.c`'s.
fn asumCore(core: anytype) ?Rule {
    inline for (thunder_asum) |c| if (is(core, c)) return .{ .serial_max = 10000 };
    return null;
}

/// `kernel/arm64/dot.c`'s tables.
fn dotCore(comptime F: type, core: anytype) ?Rule {
    if (is(core, .neoversev1)) return switch (F) {
        f64 => .{ .serial_max = 64500, .tiers = comptime &.{ upTo(100000, 2), upTo(150000, 4), upTo(260000, 8), upTo(360000, 16), upTo(520000, 24), upTo(1010000, 56) } },
        f32 => .{ .serial_max = 110000, .tiers = comptime &.{ upTo(200000, 2), upTo(280000, 4), upTo(520000, 8), upTo(830000, 16), upTo(1010000, 24) } },
        else => null,
    };
    if (is(core, .a64fx)) return switch (F) {
        f64 => .{ .serial_max = 11000, .tiers = comptime &.{ upTo(20000, 2), upTo(35000, 4), upTo(50000, 6), upTo(440000, 8), upTo(880000, 16), upTo(1020000, 24) } },
        f32 => .{ .serial_max = 22000, .tiers = comptime &.{ upTo(39000, 2), upTo(79000, 4), upTo(120000, 6), upTo(1020000, 8) } },
        else => null,
    };
    return null;
}

/// `interface/gemv.c`'s tables.
fn gemvCore(comptime F: type, core: anytype) ?Rule {
    if (F != f32 and F != f64) return null;
    if (is(core, .neoversev1)) return switch (F) {
        f64 => .{ .serial_max = 8099, .tiers = comptime &.{ .{ .below = 12100, .max = 2 }, .{ .below = 36100, .max = 4 }, .{ .below = 84100, .max = 8 }, .{ .below = 348100, .max = 16 }, .{ .below = 435600, .max = 24 }, .{ .below = 810000, .max = 32 }, .{ .below = 1050625, .max = 40 } } },
        else => .{ .serial_max = 25599, .tiers = comptime &.{ .{ .below = 63001, .max = 4 }, .{ .below = 202500, .max = 8 }, .{ .below = 806404, .max = 16 }, .{ .below = 1638400, .max = 32 } } },
    };
    if (is(core, .neoversev2)) return .{ .serial_max = 24963, .tiers = comptime &.{ .{ .below = 145924, .max = 8 }, .{ .below = 692224, .max = 16 }, .{ .below = 1638400, .max = 32 } } };
    return null;
}

/// `interface/gemm.c`'s tables, single precision only.
fn gemmCore(comptime F: type, core: anytype) ?Rule {
    if (F != f32) return null;
    if (is(core, .neoversev1)) return .{ .serial_max = 262143, .tiers = comptime &.{ .{ .below = 1124864, .max = 6 }, .{ .below = 7880599, .max = 12 }, .{ .below = 17173512, .max = 16 }, .{ .below = 33386248, .max = 20 }, .{ .below = 57066625, .max = 24 }, .{ .below = 91733851, .max = 32 }, .{ .below = 265847707, .max = 40 }, .{ .below = 458314011, .max = 48 }, .{ .below = 729000000, .max = 56 } } };
    if (is(core, .neoversev2)) return .{ .serial_max = 124999, .tiers = comptime &.{ .{ .below = 1092727, .max = 6 }, .{ .below = 2628072, .max = 8 }, .{ .below = 8000000, .max = 12 }, .{ .below = 20346417, .max = 16 }, .{ .below = 57066625, .max = 24 }, .{ .below = 91125000, .max = 28 }, .{ .below = 238328000, .max = 40 }, .{ .below = 454756609, .max = 48 }, .{ .below = 857375000, .max = 56 }, .{ .below = 1073741824, .max = 64 } } };
    return null;
}

/// `dims` multiplied, saturating: a rule's `work`.
pub fn product(dims: []const u64) u64 {
    var p: u64 = 1;
    for (dims) |d| p *|= d;
    return p;
}
