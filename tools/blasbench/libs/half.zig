//! `half`'s races: bfloat16 `sbgemm` and `sbdot`, each library's Fortran-ABI
//! routine against rstd's `gemmHalf` and `sbdot` (#1318). OpenBLAS has them
//! only when built with `BUILD_BFLOAT16`; a library without one shows `-`.

const std = @import("std");
const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const kernels = @import("../kernels/__root__.zig");
const lb = @import("__root__.zig");
const tb = @import("table.zig");

const Io = std.Io;
const blas = rstd.math.kernels.blas;
const BF16 = blas.types.BFloat16;
const clock = bb.clock;
const l1_timing = bb.l1_timing;
const l3_timing = bb.l3_timing;
const gemm_sizes = kernels.gemm_sizes;
const rstd_alloc = lb.rstd_alloc;
const Entrants = tb.Entrants;
const lib_cols = tb.lib_cols;
const lib_count = tb.lib_count;
const printHeader = tb.printHeader;
const printLead = tb.printLead;
const rstdFirst = tb.rstdFirst;
const rstd_col = tb.rstd_col;
const sectionMark = tb.sectionMark;
const sumBound = tb.sumBound;

const cols = lib_cols[0..lib_count].*;
/// `sbdot`'s lengths: in L1, L2, L3 and memory.
const dot_sizes = [_]usize{ 1024, 16384, 262144, 4194304 };
/// The `sbgemm` entries checked against the f64 reference.
const samples = 256;

const GemmSig = fn ([*]const u8, [*]const u8, *const c_int, *const c_int, *const c_int, *const f32, [*]const BF16, *const c_int, [*]const BF16, *const c_int, *const f32, [*]f32, *const c_int) callconv(.c) void;
const DotSig = fn (*const c_int, [*]const BF16, *const c_int, [*]const BF16, *const c_int) callconv(.c) f32;

fn toF32(x: BF16) f32 {
    return @bitCast(@as(u32, @backingInt(x)) << 16);
}

/// Random bfloat16s in [-1, 1].
fn fill(rand: std.Random, x: []BF16) void {
    for (x) |*v| {
        const f: f32 = @floatCast(rand.float(f64) * 2 - 1);
        v.* = @fromBackingInt(@as(u16, @truncate(@as(u32, @bitCast(f)) >> 16)));
    }
}

const GemmCall = struct {
    f: ?*const GemmSig,
    n: usize,
    a: [*]const BF16,
    b: [*]const BF16,
    c: [*]f32,

    fn call(s: *const GemmCall) void {
        const n = s.n;
        if (s.f) |f| {
            const ni: c_int = @intCast(n);
            const one: f32 = 1;
            return f("N", "N", &ni, &ni, &ni, &one, s.a, &ni, s.b, &ni, &one, s.c, &ni);
        }
        blas.gemmHalf(rstd_alloc, lb.rstd_io, .bf16_to_f32, .n, .n, n, n, n, 1, s.a[0 .. n * n], n, s.b[0 .. n * n], n, 1, s.c[0 .. n * n], n) catch |e| lb.fail(e);
    }

    pub fn run(o: *anyopaque) void {
        const s: *GemmCall = @ptrCast(@alignCast(o));
        s.call();
    }
};

const DotCall = struct {
    f: ?*const DotSig,
    n: usize,
    x: [*]const BF16,
    y: [*]const BF16,
    out: f32 = 0,

    fn call(s: *DotCall) void {
        if (s.f) |f| {
            const ni: c_int = @intCast(s.n);
            const one: c_int = 1;
            s.out = f(&ni, s.x, &one, s.y, &one);
            return;
        }
        const x = blas.ConstStrided(BF16).init(s.x[0..s.n], s.n, 1) catch unreachable;
        const y = blas.ConstStrided(BF16).init(s.y[0..s.n], s.n, 1) catch unreachable;
        s.out = blas.sbdot(lb.rstd_io, x, y) catch |e| blk: {
            lb.fail(e);
            break :blk 0;
        };
    }

    pub fn run(o: *anyopaque) void {
        const s: *DotCall = @ptrCast(@alignCast(o));
        s.call();
    }
};

/// Entry `k`'s place in an `n x n` matrix: spread over it.
fn sampleAt(n: usize, k: usize) [2]usize {
    const at = (k * 7919) % (n * n);
    return .{ at % n, at / n };
}

/// `C(i, j)` of `c0 + A B` in f64 and the size of its terms.
fn gemmRef(n: usize, a: []const BF16, b: []const BF16, c0: []const f32, i: usize, j: usize) [2]f64 {
    var sum: f64 = c0[i + j * n];
    var size: f64 = @abs(sum);
    for (0..n) |l| {
        const p = @as(f64, toF32(a[i + l * n])) * toF32(b[l + j * n]);
        sum += p;
        size += @abs(p);
    }
    return .{ sum, size };
}

fn eps(x: f64, want: f64, size: f64) f64 {
    return @abs(x - want) / (size * std.math.floatEps(f32));
}

pub fn libHalf(io: Io, gpa: std.mem.Allocator) !void {
    sectionMark("half");
    try clock(io, "half start");
    std.debug.print(
        \\
        \\bfloat16, each library's Fortran-ABI routine against rstd's: `sbgemm` NN, square, `C += A*B` in `f32` (rates by 2n³), and `sbdot` at unit strides (rates by 2n): GFLOP/s, best of {d} and {d} batches of at least {d} and {d} ms; ratios are over OpenBLAS. {s} {s}
        \\
        \\
    , .{ l3_timing.batches, l1_timing.batches, @divTrunc(l3_timing.min_ns, std.time.ns_per_ms), @divTrunc(l1_timing.min_ns, std.time.ns_per_ms), lb.io_note, tb.diff_note });
    printHeader("routine | n", "------- | -:", &cols);
    try raceGemm(io, gpa);
    try raceDot(io, gpa);
}

fn raceGemm(io: Io, gpa: std.mem.Allocator) !void {
    const max_n = gemm_sizes[gemm_sizes.len - 1];
    const len = max_n * max_n;
    const a = try gpa.alignedAlloc(BF16, .@"64", len);
    defer gpa.free(a);
    const b = try gpa.alignedAlloc(BF16, .@"64", len);
    defer gpa.free(b);
    const c = try gpa.alignedAlloc(f32, .@"64", len);
    defer gpa.free(c);
    const c0 = try gpa.alloc(f32, len);
    defer gpa.free(c0);
    const mine = try gpa.alloc(f32, samples);
    defer gpa.free(mine);
    var rng = std.Random.DefaultPrng.init(5);
    const rand = rng.random();
    fill(rand, a);
    fill(rand, b);
    for (c0) |*z| z.* = @floatCast(rand.float(f64) * 2 - 1);
    const fns = [cols.len]?*const GemmSig{ lb.lookupF(.openblas, *const GemmSig, "sbgemm"), null, lb.lookupF(.blis, *const GemmSig, "sbgemm"), null, lb.lookupF(.mkl, *const GemmSig, "sbgemm"), lb.lookupF(.armpl, *const GemmSig, "sbgemm") };
    for (gemm_sizes) |n| {
        if (n > lb.n_max) continue;
        const m = n * n;
        var es: Entrants(GemmCall, cols.len) = .{};
        for (0..cols.len) |o| {
            const i = rstdFirst(o);
            if (!cols[i].shown() or (i != rstd_col and fns[i] == null)) continue;
            const ctx = es.add(i, .{ .f = fns[i], .n = n, .a = a.ptr, .b = b.ptr, .c = c.ptr });
            @memcpy(c[0..m], c0[0..m]);
            ctx.call();
            if (lb.lib_err) |err| return err;
            var worst: f64 = 0;
            for (0..samples) |k| {
                const at = sampleAt(n, k);
                const r = gemmRef(n, a[0..m], b[0..m], c0[0..m], at[0], at[1]);
                const got = c[at[0] + at[1] * n];
                if (i == rstd_col) {
                    mine[k] = got;
                    worst = @max(worst, eps(got, r[0], r[1]));
                } else worst = @max(worst, eps(got, mine[k], r[1]));
            }
            if (i == rstd_col) {
                es.mine = .{ .err = worst, .bits = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(c[0..m])) };
            } else es.diffs[i] = .{ .eps = worst, .bound = sumBound(n) };
        }
        const nf: f64 = @floatFromInt(n);
        const rates = try es.race(io, l3_timing, 2 * nf * nf * nf);
        printLead("| sbgemm | {d} | ", .{n});
        es.print(&cols, &rates);
    }
}

fn raceDot(io: Io, gpa: std.mem.Allocator) !void {
    const max_n = dot_sizes[dot_sizes.len - 1];
    const x = try gpa.alignedAlloc(BF16, .@"64", max_n);
    defer gpa.free(x);
    const y = try gpa.alignedAlloc(BF16, .@"64", max_n);
    defer gpa.free(y);
    var rng = std.Random.DefaultPrng.init(6);
    const rand = rng.random();
    fill(rand, x);
    fill(rand, y);
    const fns = [cols.len]?*const DotSig{ lb.lookupF(.openblas, *const DotSig, "sbdot"), null, lb.lookupF(.blis, *const DotSig, "sbdot"), null, lb.lookupF(.mkl, *const DotSig, "sbdot"), lb.lookupF(.armpl, *const DotSig, "sbdot") };
    for (dot_sizes) |n| {
        var want: f64 = 0;
        var size: f64 = 0;
        for (x[0..n], y[0..n]) |u, v| {
            const p = @as(f64, toF32(u)) * toF32(v);
            want += p;
            size += @abs(p);
        }
        var es: Entrants(DotCall, cols.len) = .{};
        var mine: f32 = 0;
        for (0..cols.len) |o| {
            const i = rstdFirst(o);
            if (!cols[i].shown() or (i != rstd_col and fns[i] == null)) continue;
            const ctx = es.add(i, .{ .f = fns[i], .n = n, .x = x.ptr, .y = y.ptr });
            ctx.call();
            if (lb.lib_err) |err| return err;
            if (i == rstd_col) {
                mine = ctx.out;
                es.mine = .{ .err = eps(ctx.out, want, size), .bits = @as(u32, @bitCast(ctx.out)) };
            } else es.diffs[i] = .{ .eps = eps(ctx.out, mine, size), .bound = sumBound(n) };
        }
        const rates = try es.race(io, l1_timing, 2 * @as(f64, @floatFromInt(n)));
        printLead("| sbdot | {d} | ", .{n});
        es.print(&cols, &rates);
    }
}
