//! pffft's FFT (marton78/pffft efc1dd2d, `src/pffft_priv_impl.h` as
//! `src/pffft.c` builds it for `f32` and `src/pffft_double.c` for `f64`,
//! #151; UCAR, LICENSE): its setup, transform and
//! convolution, the kernels in `cfft.zig`, `rfftf.zig`, `rfftb.zig` and
//! `finalize.zig` over `simd.zig`'s macro layer. Sizes are pffft's: real
//! `n` a multiple of 32, complex a multiple of 16, `n / 32` or `n / 16`
//! of the form `2^a 3^b 5^c`, `n` at most `2^26`. Transforms are unscaled.
//! With AVX, sizes 8 lanes take (`validFor`) run 8 wide (`finalize8.zig`,
//! N35), so the unordered order depends on the size and the core. A
//! transform's steps also run through `io` (`transformThrough`, `runner.zig`;
//! complex N164, real N174).

const std = @import("std");
const sysinfo = @import("builtin");
const simd = @import("simd.zig");
const cfft = @import("cfft.zig");
const rfftf = @import("rfftf.zig");
const rfftb = @import("rfftb.zig");
const finalize = @import("finalize.zig");
const finalize8 = @import("finalize8.zig");
const runners = @import("runner.zig");
const ComptimeAllocator = @import("../ComptimeAllocator.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const Kind = enum { real, complex };

/// Whether pffft serves `T`: `f32`, and `f64` as `pffft_double.c` (#151).
pub fn takes(comptime T: type) bool {
    return T == f32 or T == f64;
}

/// `SetupOf(T)` where pffft serves `T`, else a placeholder no plan builds.
pub fn Simd(comptime T: type) type {
    return if (takes(T)) SetupOf(T) else struct {
        pub fn deinit(_: *@This(), _: Allocator) void {}
    };
}

comptime {
    // `Plan(T)` hands its values to pffft as interleaved floats
    for (.{ f32, f64 }) |T| {
        const C = std.math.Complex(T);
        std.debug.assert(@sizeOf(C) == 2 * @sizeOf(T) and @offsetOf(C, "re") == 0 and @offsetOf(C, "im") == @sizeOf(T));
    }
}

/// `IFAC_MAX_SIZE`: the factors, plus `n` and their count.
const ifac_max = 25;

/// `pffft_min_fft_size`.
pub fn minSize(kind: Kind) usize {
    return minFor(kind, 4);
}

fn minFor(kind: Kind, lanes: usize) usize {
    return switch (kind) {
        .real => 2 * lanes * lanes,
        .complex => lanes * lanes,
    };
}

/// `pffft_is_valid_size`, and `pffft_new_setup`'s bound.
pub fn validSize(n: usize, kind: Kind) bool {
    return validFor(n, kind, 4);
}

/// `validSize` for `lanes`-wide steps.
fn validFor(n: usize, kind: Kind, lanes: usize) bool {
    if (n == 0 or n > 1 << 26) return false;
    const n_min = minFor(kind, lanes);
    var r = n;
    while (r >= 5 * n_min and r % 5 == 0) r /= 5;
    while (r >= 3 * n_min and r % 3 == 0) r /= 3;
    while (r >= 2 * n_min and r % 2 == 0) r /= 2;
    return r == n_min;
}

/// `PFFFT_Setup` (`PFFFTD_Setup` for `f64`): immutable once built, so one
/// serves every thread.
pub fn SetupOf(comptime T: type) type {
    return struct {
        const Self = @This();
        /// Whether the 8-lane steps build: `f32` with AVX, and in tests on any target.
        const eight = T == f32 and (simd.wide or sysinfo.is_test);

        n: usize,
        /// the vectors' width: 8 with AVX at the sizes it takes, else 4
        lanes: usize,
        /// complex vectors: `n / 2 lanes` real, `n / lanes` complex
        ncvec: usize,
        ifac: [ifac_max]usize,
        kind: Kind,
        /// `e` (`2 (lanes - 1) ncvec` floats), then the passes' twiddles (`2 ncvec`)
        data: []align(32) const T,

        /// `pffft_new_setup`; `n` must pass `validSize`. `allocator` is an
        /// `Allocator`, or a `ComptimeAllocator` for the static plans.
        pub fn init(allocator: anytype, n: usize, kind: Kind) Allocator.Error!Self {
            std.debug.assert(validSize(n, kind));
            return initLanes(allocator, n, kind, if (eight and simd.wide and validFor(n, kind, 8)) 8 else 4);
        }

        /// `init` at a given width, 4 or 8 (which every target runs, if slowly), for tests.
        pub fn initLanes(allocator: anytype, n: usize, kind: Kind, lanes: usize) Allocator.Error!Self {
            std.debug.assert(validFor(n, kind, lanes));
            const ncvec = (if (kind == .real) n / 2 else n) / lanes;
            const data = try allocator.alignedAlloc(T, .@"32", 2 * lanes * ncvec);
            @memset(data, 0); // the real twiddles leave gaps
            var s: Self = .{ .n = n, .lanes = lanes, .ncvec = ncvec, .ifac = @splat(0), .kind = kind, .data = data };
            const rows = lanes - 1;
            const ev = data[0 .. 2 * rows * ncvec];
            const pi = simd.lit(T, simd.m_pi);
            const nf: T = @floatFromInt(n);
            for (0..ncvec) |k| {
                const i = k / lanes;
                const j = k % lanes;
                const kf: T = @floatFromInt(k);
                for (0..rows) |m| {
                    const mf: T = @floatFromInt(m + 1);
                    const a = -2 * pi * mf * kf / nf;
                    ev[(2 * (i * rows + m) + 0) * lanes + j] = @cos(a);
                    ev[(2 * (i * rows + m) + 1) * lanes + j] = @sin(a);
                }
            }
            const wa = data[2 * rows * ncvec ..];
            switch (kind) {
                .real => rffti1(T, n / lanes, wa, &s.ifac),
                .complex => cffti1(T, n / lanes, wa, &s.ifac),
            }
            // `validSize` leaves only the factors 2, 3, 4, 5 and 8
            var m: usize = 1;
            for (s.ifac[2..][0..s.ifac[1]]) |f| m *= f;
            std.debug.assert(m == n / lanes);
            return s;
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.data);
            self.* = undefined;
        }

        /// A comptime-built setup's tables as a constant.
        pub fn freeze(comptime self: *Self) void {
            self.data = ComptimeAllocator.freeze(T, .@"32", self.data);
        }

        fn e(self: *const Self, comptime lanes: usize) simd.For(T, lanes).ConstPtr {
            return @ptrCast(self.data.ptr);
        }

        fn twiddle(self: *const Self) [*]const T {
            return self.data[2 * (self.lanes - 1) * self.ncvec ..].ptr;
        }

        /// `pffft_transform_internal`: `n` reals (complex: `2 n` floats,
        /// interleaved) from `input` to `output`, which may be the same;
        /// `scratch` holds as many and overlaps neither. `ordered` is `pffft_transform_ordered`'s
        /// natural order, else pffft's own (`pffft_transform`).
        pub fn transform(self: *const Self, finput: [*]const T, foutput: [*]T, scratch: [*]T, forward: bool, ordered: bool) void {
            const serial: runners.Serial = .{};
            self.transformWith(serial, finput, foutput, scratch, forward, ordered) catch |err| switch (err) {};
        }

        /// `transform` through `io`: each step in `parts` chunks on up to
        /// `workers` workers, the same bits as `transform` (N164, N174).
        pub fn transformThrough(self: *const Self, io: Io, parts: usize, workers: u32, finput: [*]const T, foutput: [*]T, scratch: [*]T, forward: bool, ordered: bool) Io.Cancelable!void {
            const threaded: runners.Threaded = .{ .io = io, .parts = parts, .workers = workers };
            return self.transformWith(threaded, finput, foutput, scratch, forward, ordered);
        }

        fn transformWith(self: *const Self, runner: anytype, finput: [*]const T, foutput: [*]T, scratch: [*]T, forward: bool, ordered: bool) @TypeOf(runner).Error!void {
            if (eight and self.lanes == 8)
                return self.transformFor(8, runner, finput, foutput, scratch, forward, ordered)
            else
                return self.transformFor(4, runner, finput, foutput, scratch, forward, ordered);
        }

        fn transformFor(self: *const Self, comptime lanes: usize, runner: anytype, finput: [*]const T, foutput: [*]T, scratch: [*]T, forward: bool, ordered: bool) @TypeOf(runner).Error!void {
            const S = simd.For(T, lanes);
            const C = cfft.For(T, lanes);
            const RF = rfftf.For(T, lanes);
            const RB = rfftb.For(T, lanes);
            const F = if (lanes == 8) finalize8 else finalize.For(T);
            const ConstPtr = S.ConstPtr;
            const Ptr = S.Ptr;
            const Steps = TransformSteps(T, lanes);
            const ncvec = self.ncvec;
            const nf_odd = self.ifac[1] & 1 == 1;
            var vinput: ConstPtr = @ptrCast(finput);
            const voutput: Ptr = @ptrCast(foutput);
            const buff = [2]Ptr{ voutput, @ptrCast(scratch) };
            var ib: u1 = @intFromBool(nf_odd != ordered);
            const e_ = self.e(lanes);
            const ifac = self.ifac[0..];
            const blocks = ncvec / F.block;

            if (forward) {
                ib = ~ib;
                if (self.kind == .real) {
                    ib = @intFromBool(try RF.rfftf1(ncvec * 2, vinput, buff[ib], buff[~ib], self.twiddle(), ifac, runner) != buff[0]);
                    try runner.run(blocks, Steps.Step{ .in = buff[ib], .out = buff[~ib], .e = e_, .ncvec = ncvec }, Steps.realFinalizeBlocks);
                } else {
                    try runner.run(ncvec, Steps.Step{ .in = vinput, .out = buff[ib] }, Steps.uninterleave);
                    ib = @intFromBool(try C.cfftf1(ncvec, buff[ib], buff[~ib], buff[ib], self.twiddle(), ifac, -1, runner) != buff[0]);
                    try runner.run(blocks, Steps.Step{ .in = buff[ib], .out = buff[~ib], .e = e_ }, Steps.finalizeBlocks);
                }
                if (ordered) {
                    if (self.kind == .real) {
                        try runner.run(F.realSteps(self.n, true), Steps.Step{ .in = buff[~ib], .out = buff[ib], .n = self.n, .forward = true }, Steps.realReorder);
                    } else try runner.run(ncvec, Steps.Step{ .in = buff[~ib], .out = buff[ib], .ncvec = ncvec, .forward = true }, Steps.reorder);
                } else ib = ~ib;
            } else {
                if (vinput == buff[ib]) ib = ~ib; // finput == foutput
                if (ordered) {
                    if (self.kind == .real) {
                        try runner.run(F.realSteps(self.n, false), Steps.Step{ .in = vinput, .out = buff[ib], .n = self.n, .forward = false }, Steps.realReorder);
                    } else try runner.run(ncvec, Steps.Step{ .in = vinput, .out = buff[ib], .ncvec = ncvec, .forward = false }, Steps.reorder);
                    vinput = buff[ib];
                    ib = ~ib;
                }
                if (self.kind == .real) {
                    try runner.run(blocks, Steps.Step{ .in = vinput, .out = buff[ib], .e = e_, .ncvec = ncvec }, Steps.realPreprocessBlocks);
                    ib = @intFromBool(try RB.rfftb1(ncvec * 2, buff[ib], buff[0], buff[1], self.twiddle(), ifac, runner) != buff[0]);
                } else {
                    try runner.run(blocks, Steps.Step{ .in = vinput, .out = buff[ib], .e = e_ }, Steps.preprocessBlocks);
                    ib = @intFromBool(try C.cfftf1(ncvec, buff[ib], buff[0], buff[1], self.twiddle(), ifac, 1, runner) != buff[0]);
                    try runner.run(ncvec, Steps.Step{ .in = buff[ib], .out = buff[ib] }, Steps.interleave);
                }
            }

            if (buff[ib] != voutput) {
                // only when finput == foutput
                std.debug.assert(@intFromPtr(finput) == @intFromPtr(foutput));
                try runner.run(ncvec, Steps.Step{ .in = buff[ib], .out = voutput }, Steps.copy);
                ib = ~ib;
            }
            std.debug.assert(buff[ib] == voutput);
        }

        /// `pffft_zconvolve_accumulate`: `ab += a b scaling` on spectra in
        /// pffft's order. The three may alias.
        pub fn convolveAccumulate(self: *const Self, a: [*]const T, b: [*]const T, ab: [*]T, scaling: T) void {
            if (eight and self.lanes == 8)
                self.convolveFor(8, a, b, ab, scaling)
            else
                self.convolveFor(4, a, b, ab, scaling);
        }

        fn convolveFor(self: *const Self, comptime lanes: usize, a: [*]const T, b: [*]const T, ab: [*]T, scaling: T) void {
            const S = simd.For(T, lanes);
            const ncvec = self.ncvec;
            const va: S.ConstPtr = @ptrCast(a);
            const vb: S.ConstPtr = @ptrCast(b);
            const vab: S.Ptr = @ptrCast(ab);
            const vscal = S.ld(scaling);

            // a real spectrum's `X[0]` and `X[n/2]`, both real, share lane 0
            const ar0 = a[0];
            const ai0 = a[lanes];
            const br0 = b[0];
            const bi0 = b[lanes];
            const abr0 = ab[0];
            const abi0 = ab[lanes];

            var i: usize = 0;
            while (i < ncvec) : (i += 2) {
                var ar = va[2 * i + 0];
                var ai = va[2 * i + 1];
                var br = vb[2 * i + 0];
                var bi = vb[2 * i + 1];
                S.cplxMul(&ar, &ai, br, bi);
                vab[2 * i + 0] = S.madd(ar, vscal, vab[2 * i + 0]);
                vab[2 * i + 1] = S.madd(ai, vscal, vab[2 * i + 1]);
                ar = va[2 * i + 2];
                ai = va[2 * i + 3];
                br = vb[2 * i + 2];
                bi = vb[2 * i + 3];
                S.cplxMul(&ar, &ai, br, bi);
                vab[2 * i + 2] = S.madd(ar, vscal, vab[2 * i + 2]);
                vab[2 * i + 3] = S.madd(ai, vscal, vab[2 * i + 3]);
            }
            if (self.kind == .real) {
                ab[0] = abr0 + ar0 * br0 * scaling;
                ab[lanes] = abi0 + ai0 * bi0 * scaling;
            }
        }
    };
}

/// The `f32` setup.
pub const Setup = SetupOf(f32);

/// A transform's steps around the passes, each over a range of its
/// vectors, blocks or reorder steps, for `transformFor`'s runner.
fn TransformSteps(comptime T: type, comptime lanes: usize) type {
    return struct {
        const S = simd.For(T, lanes);
        const F = if (lanes == 8) finalize8 else finalize.For(T);

        const Step = struct {
            in: S.ConstPtr,
            out: S.Ptr,
            e: S.ConstPtr = undefined,
            ncvec: usize = 0,
            n: usize = 0,
            forward: bool = false,
        };

        fn uninterleave(s: Step, k0: usize, k1: usize) void {
            for (k0..k1) |k| s.out[k * 2 ..][0..2].* = S.uninterleave2(s.in[k * 2], s.in[k * 2 + 1]);
        }

        fn interleave(s: Step, k0: usize, k1: usize) void {
            for (k0..k1) |k| s.out[k * 2 ..][0..2].* = S.interleave2(s.in[k * 2], s.in[k * 2 + 1]);
        }

        fn copy(s: Step, k0: usize, k1: usize) void {
            for (k0..k1) |k| {
                const a = s.in[2 * k];
                const b = s.in[2 * k + 1];
                s.out[2 * k] = a;
                s.out[2 * k + 1] = b;
            }
        }

        fn finalizeBlocks(s: Step, k0: usize, k1: usize) void {
            F.cplxFinalize(k0, k1, s.in, s.out, s.e);
        }

        fn preprocessBlocks(s: Step, k0: usize, k1: usize) void {
            F.cplxPreprocess(k0, k1, s.in, s.out, s.e);
        }

        fn realFinalizeBlocks(s: Step, k0: usize, k1: usize) void {
            F.realFinalize(k0, k1, s.ncvec, s.in, s.out, s.e);
        }

        fn realPreprocessBlocks(s: Step, k0: usize, k1: usize) void {
            F.realPreprocess(k0, k1, s.ncvec, s.in, s.out, s.e);
        }

        fn realReorder(s: Step, k0: usize, k1: usize) void {
            F.zreorderReal(s.n, k0, k1, @ptrCast(s.in), @ptrCast(s.out), s.forward);
        }

        fn reorder(s: Step, k0: usize, k1: usize) void {
            F.zreorderComplex(s.ncvec, k0, k1, @ptrCast(s.in), @ptrCast(s.out), s.forward);
        }
    };
}

/// `decompose`: `n`'s factors from `ntryh` into `ifac[2..]`, a 2 first.
fn decompose(n: usize, ifac: *[ifac_max]usize, ntryh: []const usize) usize {
    var nl = n;
    var nf: usize = 0;
    for (ntryh) |ntry| {
        while (nl != 1) {
            const nq = nl / ntry;
            const nr = nl - ntry * nq;
            if (nr != 0) break;
            std.debug.assert(2 + nf < ifac_max);
            ifac[2 + nf] = ntry;
            nf += 1;
            nl = nq;
            if (ntry == 2 and nf != 1) {
                var i: usize = 2;
                while (i <= nf) : (i += 1) {
                    const ib = nf - i + 2;
                    ifac[ib + 1] = ifac[ib];
                }
                ifac[2] = 2;
            }
        }
    }
    ifac[0] = n;
    ifac[1] = nf;
    return nf;
}

/// `rffti1_ps`: the real passes' factors and twiddles for `n` vectors.
fn rffti1(comptime T: type, n: usize, wa: []T, ifac: *[ifac_max]usize) void {
    const nf = decompose(n, ifac, &.{ 4, 2, 3, 5 });
    const argh = (2 * simd.lit(T, simd.m_pi)) / @as(T, @floatFromInt(n));
    var is: usize = 0;
    var l1: usize = 1;
    for (1..nf) |k1| {
        const ip = ifac[k1 + 1];
        var ld: usize = 0;
        const l2 = l1 * ip;
        const ido = n / l2;
        for (1..ip) |_| {
            var i = is;
            var fi: usize = 0;
            ld += l1;
            const argld = @as(T, @floatFromInt(ld)) * argh;
            var ii: usize = 3;
            while (ii <= ido) : (ii += 2) {
                i += 2;
                fi += 1;
                const arg = @as(T, @floatFromInt(fi)) * argld;
                wa[i - 2] = @cos(arg);
                wa[i - 1] = @sin(arg);
            }
            is += ido;
        }
        l1 = l2;
    }
}

/// `cffti1_ps`: the complex passes' factors and twiddles for `n` vectors;
/// radix 8 only for `n == 8` (pffft's measurements).
fn cffti1(comptime T: type, n: usize, wa: []T, ifac: *[ifac_max]usize) void {
    const ntryh: []const usize = if (n == 8) &.{ 5, 3, 8, 4, 2 } else &.{ 5, 3, 4, 2 };
    const nf = decompose(n, ifac, ntryh);
    const argh = (2 * simd.lit(T, simd.m_pi)) / @as(T, @floatFromInt(n));
    var i: usize = 1;
    var l1: usize = 1;
    for (1..nf + 1) |k1| {
        const ip = ifac[k1 + 1];
        var ld: usize = 0;
        const l2 = l1 * ip;
        const ido = n / l2;
        const idot = ido + ido + 2;
        for (1..ip) |_| {
            const ia = i;
            var fi: usize = 0;
            wa[i - 1] = 1;
            wa[i] = 0;
            ld += l1;
            const argld = @as(T, @floatFromInt(ld)) * argh;
            var ii: usize = 4;
            while (ii <= idot) : (ii += 2) {
                i += 2;
                fi += 1;
                const arg = @as(T, @floatFromInt(fi)) * argld;
                wa[i - 1] = @cos(arg);
                wa[i] = @sin(arg);
            }
            if (ip > 16) {
                wa[ia - 1] = wa[i - 1];
                wa[ia] = wa[i];
            }
        }
        l1 = l2;
    }
}

test "validSize: pffft's sizes" {
    const testing = std.testing;
    for ([_]usize{ 32, 64, 96, 160, 480, 1024, 1 << 26 }) |n| try testing.expect(validSize(n, .real));
    for ([_]usize{ 0, 16, 48, 224, 32 * 7, 1 << 27 }) |n| try testing.expect(!validSize(n, .real));
    for ([_]usize{ 16, 48, 80, 144, 4800 }) |n| try testing.expect(validSize(n, .complex));
    for ([_]usize{ 8, 24, 16 * 7, 16 * 11 }) |n| try testing.expect(!validSize(n, .complex));
}
