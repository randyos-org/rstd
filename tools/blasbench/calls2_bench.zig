//! The `calls2` section (T370, issue #1336; only when named, any host): the
//! cost of a small level-2 call, ns a call at n = 16 to 128: `ger` (`geru`
//! complex) and `gemv` (no transpose, issue #1414) through their slot's
//! kernel alone and the public routine, `gbmv` (kl = ku = 32) through the
//! public routine, and, when loaded, OpenBLAS's and BLIS's Fortran-ABI
//! routines, as `lib2` calls them.

const std = @import("std");
const Io = std.Io;
const rstd = @import("rstd");
const bench = @import("bench.zig");
const bb = @import("blas_bench.zig");
const kernels = @import("kernels/__root__.zig");
const libs = @import("libs/__root__.zig");
const xl2 = @import("ext/level2.zig");
const pr = @import("ext/pair.zig");
const xr = @import("ext/__root__.zig");

const blas = rstd.math.kernels.blas;
const fail = libs.fail;
const Prec = bb.Prec;
const Num = libs.Num;
const cast = libs.cast;
const band_k = xr.band_k;
const fc = pr.fc;
const num = pr.num;
const one_c = pr.one_c;
const band_kc = pr.band_kc;
const sc = pr.sc;

const timing: bench.Timing = .{ .min_ns = 20 * std.time.ns_per_ms, .batches = 7 };
const sizes = [_]usize{ 16, 32, 64, 128 };
/// `gbmv`'s band rows, as `lib2`'s.
const rows = 2 * band_k + 1;

const Op = enum { ger, gbmv, gemv };

pub fn run(io: Io, gpa: std.mem.Allocator) !void {
    _ = io;
    try bb.clock(libs.rstd_io, "calls2 start");
    std.debug.print(
        \\
        \\ns a call, best of {d} batches of at least {d} ms; rstd's `Io` ({s}); `kernel` is `ger`'s or `gemv`'s slot kernel alone, `rstd` the public routine; `gbmv` kl = ku = 32
        \\
        \\| routine | p | n | kernel | rstd | openblas | blis | rstd - kernel |
        \\| ------- | - | -: | -----: | ---: | -------: | ---: | ------------: |
        \\
    , .{ timing.batches, @divTrunc(timing.min_ns, std.time.ns_per_ms), libs.io_note });
    inline for (.{ Op.ger, Op.gemv, Op.gbmv }) |op| {
        inline for (bb.precs) |p| {
            for (sizes) |n| try race(op, p, gpa, n);
        }
    }
}

/// The operands of one size: `A` (`n` x `n`, or the band's `rows` x `n`), `x`, `y`.
fn Operands(comptime p: Prec) type {
    return struct {
        op: Op,
        n: usize,
        a: []p.F,
        x: []p.F,
        y: []p.F,

        fn ni(o: *const @This()) c_int {
            return @intCast(o.n);
        }
    };
}

fn race(comptime op: Op, comptime p: Prec, gpa: std.mem.Allocator, n: usize) !void {
    const cs = p.cs();
    const lda = if (op == .gbmv) rows else n;
    const buf = try gpa.alloc(p.F, cs * (lda * n + 2 * n));
    defer gpa.free(buf);
    var rng = std.Random.DefaultPrng.init(n);
    const r = rng.random();
    for (buf) |*v| v.* = r.float(p.F) * 2 - 1;
    const o: Operands(p) = .{ .op = op, .n = n, .a = buf[0 .. cs * lda * n], .x = buf[cs * lda * n ..][0 .. cs * n], .y = buf[cs * (lda * n + n) ..][0 .. cs * n] };
    const Sig = LibSig(op, p);
    const sym = comptime p.name ++ (if (op == .ger and p.complex) "geru" else @tagName(op));
    const L = Lib(op, p);
    var k: Kernel(op, p) = .{ .o = &o };
    var me: Rstd(op, p) = .{ .o = &o };
    var ob: L = .{ .o = &o, .f = libs.lookupF(.openblas, *const Sig, sym) };
    var bl: L = .{ .o = &o, .f = libs.lookupF(.blis, *const Sig, sym) };
    var calls: [4]bench.Call = undefined;
    var col: [4]usize = undefined;
    var count: usize = 0;
    if (op != .gbmv) {
        calls[count] = .of(&k);
        col[count] = 0;
        count += 1;
    }
    calls[count] = .of(&me);
    col[count] = 1;
    count += 1;
    if (ob.f != null) {
        calls[count] = .of(&ob);
        col[count] = 2;
        count += 1;
    }
    if (bl.f != null) {
        calls[count] = .of(&bl);
        col[count] = 3;
        count += 1;
    }
    var secs: [4]f64 = @splat(0);
    try bench.race(libs.rstd_io, timing, calls[0..count], &secs);
    if (libs.lib_err) |err| return err;
    var ns: [4]?f64 = @splat(null);
    for (0..count) |i| ns[col[i]] = secs[i] * 1e9;
    std.debug.print("| {t} | {s} | {d} | ", .{ op, p.name, n });
    for (ns) |v| {
        if (v) |x| std.debug.print("{d:.1} | ", .{x}) else std.debug.print("- | ", .{});
    }
    if (ns[0]) |kn| std.debug.print("{d:.1} |\n", .{ns[1].? - kn}) else std.debug.print("- |\n", .{});
}

/// `ger`'s or `gemv`'s slot kernel, called as the routine calls it for unit
/// strides.
fn Kernel(comptime op: Op, comptime p: Prec) type {
    return struct {
        o: *const Operands(p),

        pub fn run(ctx: *anyopaque) void {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            const o = s.o;
            const n: isize = @intCast(o.n);
            // `gemv_n`'s `y` blocks: 2 n at most
            var buf: [1024]p.F = undefined;
            if (op == .gemv) {
                const kern = blas.kernel(comptime @field(blas.Slot, p.name ++ "gemv_n"));
                const al = kernels.gemv_alpha;
                const res = if (comptime p.complex)
                    kern(n, n, 0, al, 0, o.a.ptr, n, o.x.ptr, 1, o.y.ptr, 1, &buf)
                else
                    kern(n, n, 0, al, o.a.ptr, n, o.x.ptr, 1, o.y.ptr, 1, &buf);
                std.mem.doNotOptimizeAway(res);
                return;
            }
            const slot: blas.Slot = comptime @field(blas.Slot, p.name ++ (if (p.complex) "geru_k" else "ger_k"));
            const kern = blas.kernel(slot);
            const al = kernels.axpy_alpha;
            const res = if (comptime p.complex)
                kern(n, n, 0, al, 0, o.x.ptr, 1, o.y.ptr, 1, o.a.ptr, n, &buf)
            else
                kern(n, n, 0, al, o.x.ptr, 1, o.y.ptr, 1, o.a.ptr, n, &buf);
            std.mem.doNotOptimizeAway(res);
        }
    };
}

/// The public routine, as `lib2` calls it.
fn Rstd(comptime op: Op, comptime p: Prec) type {
    return struct {
        o: *const Operands(p),

        pub fn run(ctx: *anyopaque) void {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            const o = s.o;
            const T = Num(p);
            const n: isize = @intCast(o.n);
            const x = libs.view(T, cast(p, o.x.ptr), n, 1).toConst();
            if (op == .ger) {
                blas.ger(libs.rstd_alloc, libs.rstd_io, T, num(p, kernels.axpy_alpha), x, libs.view(T, cast(p, o.y.ptr), n, 1).toConst(), libs.matrix(T, cast(p, o.a.ptr), n, n, n), @intCast(n)) catch |e| return fail(e);
            } else if (op == .gemv) {
                blas.gemv(libs.rstd_alloc, libs.rstd_io, T, .n, num(p, kernels.gemv_alpha), libs.matrix(T, cast(p, o.a.ptr), n, n, n), @intCast(n), x, num(p, 1), libs.view(T, cast(p, o.y.ptr), n, 1)) catch |e| return fail(e);
            } else {
                blas.gbmv(libs.rstd_alloc, libs.rstd_io, T, .n, band_k, band_k, num(p, kernels.gemv_alpha), libs.matrix(T, cast(p, o.a.ptr), rows, n, rows), rows, x, num(p, 1), libs.view(T, cast(p, o.y.ptr), n, 1)) catch |e| return fail(e);
            }
        }
    };
}

/// The Fortran-ABI signature of `op`.
fn LibSig(comptime op: Op, comptime p: Prec) type {
    return switch (op) {
        .ger => xl2.Ger.Sig(p),
        .gbmv => xl2.Gbmv.Sig(p),
        .gemv => fn (pr.Ch, pr.In, pr.In, *const pr.Sc(p), [*]p.F, pr.In, [*]p.F, pr.In, *const pr.Sc(p), [*]p.F, pr.In, usize) callconv(.c) void,
    };
}

/// A library's Fortran-ABI routine, as `lib2` calls it.
fn Lib(comptime op: Op, comptime p: Prec) type {
    const Sig = LibSig(op, p);
    return struct {
        o: *const Operands(p),
        f: ?*const Sig,

        pub fn run(ctx: *anyopaque) void {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            const o = s.o;
            const n = o.ni();
            const f = s.f.?;
            if (op == .ger) {
                const al = sc(p, kernels.axpy_alpha);
                f(&n, &n, &al, o.x.ptr, &one_c, o.y.ptr, &one_c, o.a.ptr, &n);
            } else if (op == .gemv) {
                const al = sc(p, kernels.gemv_alpha);
                const one = sc(p, 1);
                f(&fc.N, &n, &n, &al, o.a.ptr, &n, o.x.ptr, &one_c, &one, o.y.ptr, &one_c, 1);
            } else {
                const ld: c_int = rows;
                const al = sc(p, kernels.gemv_alpha);
                const one = sc(p, 1);
                f(&fc.N, &n, &n, &band_kc, &band_kc, &al, o.a.ptr, &ld, o.x.ptr, &one_c, &one, o.y.ptr, &one_c, 1);
            }
        }
    };
}
