//! `fft.Plan`: the complex 1-D FFT of any length, PocketFFT's `pocketfft_c`
//! (`pocketfft_hdronly.h`, cpp branch, commit 4d865cba, BSD-3, LICENSE):
//! mixed radix (`cfftp/`) unless its cost model prefers Bluestein's
//! (`bluestein.zig`) for a large prime factor. For f32 and f64 at pffft's
//! sizes (`n = 16 2^a 3^b 5^c`, at most `2^26`), pffft's SIMD instead
//! (`pffft/`; f64 as `pffft_double.c`, #151). On macOS, before either, vDSP's lengths where it ran faster
//! (`vdsp.faster`, issues #155, #856): on x86_64 all but pffft's, 1.3 to
//! 2.4 times rstd's own for `f64`; on aarch64 pffft's from 3840 too (past
//! 65536 powers of 2 only, #870), 1.1 to 1.8 times pffft's, but `f64` only
//! at 16, 64 to 256 and 8192 (#912). A batch runs through `io` (`batch.zig`), its mixed
//! radix and Bluestein transforms a SIMD lane each, `vlen` at a time, as
//! `general_nd` (#916). A large `n` with a prime factor past 11 takes a
//! four-step split instead (`split.zig`, #156), its columns and rows through
//! `io`; pffft's from `insideMin` and the mixed radix from `packInsideMin`,
//! with fewer transforms than cores, run their passes through `io`
//! (`pffft/runner.zig`, #918; `cfftp.execThrough`, #1057).

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const fft = rstd.math.kernels.fft;
const cmplx = @import("cmplx.zig");
const util = @import("util.zig");
const cfftp = @import("cfftp/__root__.zig");
const bluestein = @import("bluestein.zig");
const pffft = @import("pffft/__root__.zig");
const vdsp = @import("vdsp.zig");
const batch_ = @import("batch.zig");
const split_ = @import("split.zig");
const threading = @import("../blas/threading/__root__.zig");
const blas = rstd.math.kernels.blas;
const coretypes = @import("../blas/cpu/coretypes.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const C = cmplx.C;
const Direction = fft.Direction;
const BatchLayout = fft.BatchLayout;
const BatchLayouts = fft.BatchLayouts;
const Normalization = fft.Normalization;
const Vdsp = vdsp.Vdsp;

/// The least `n` whose pffft transforms take a batch's threads inside, when
/// it has fewer transforms than cores (N164, #918): on the Intel Mac (one
/// transform, 6 workers against one thread) `f32` ran at 0.86 of one thread
/// at 2^13 and 1.26 at 2^14, `f64` at 0.84 at 2^12 and 1.26 at 2^13; past
/// L3 (2^20 `f32`) 1.1. The M6 agrees (N176, #1058): its 6 fastest cores
/// ran `f32` at 0.88 to 1.54 of one thread at 2^13 and 1.23 to 1.79 at 2^14,
/// `f64` at 1.18 to 1.65 at 2^13. Zen 3 gains from 2^15 for both (N176):
/// `f32` at 2^14 ran 0.58 to 0.94 of one thread on 2 to 15 workers, `f64`
/// 0.89 to 1.29 at 2^14 (mixed), 1.17 to 1.91 at 2^15 on 4 and 8.
pub fn insideMin(comptime T: type) usize {
    if (zen()) return 1 << 15;
    return if (T == f32) 1 << 14 else 1 << 13;
}

/// The least `n` whose mixed radix transforms (`cfftp/`) take a batch's
/// threads inside, when it has fewer transforms than cores (N175, #1057):
/// on the Intel Mac (one transform, 6 workers against one thread) `f32` ran
/// at 0.96 of one thread at 1155 and 1.26 at 1792, `f64` at 0.80 at 896 and
/// 1.11 at 1155; from 2^15 4.2 to 5.3. On aarch64, timed on the M6 (6
/// workers, `barrierCpuCount`; N182, #1111), `f32` agrees (0.84 to 0.95 at 1280,
/// 1.05 to 1.14 at 1792), but `f64` ran at 0.77 to 0.88 at 1155 and 1280 and
/// 0.94 to 1.01 at 1792, 1.13 to 1.15 at 2310: 2^11 there. Zen 3 agrees
/// (8 workers, `barrierCpuCount`; #1111): `f32` 0.80 to 0.93 at 1280, 1.02
/// to 1.37 at 1792, `f64` 0.85 to 1.01 at 1155 and 1280, 1.03 to 1.16 at 1792.
pub fn packInsideMin(comptime T: type) usize {
    if (T == f32 or sysinfo.cpu.arch.isAarch64() or zen()) return 1 << 11;
    return 1 << 10;
}

/// Whether this is a Zen core (`blas.coreType`).
fn zen() bool {
    const core = blas.coreType();
    if (@TypeOf(core) == ?coretypes.X86CoreType) if (core) |c| return c == .zen;
    return false;
}

pub fn Plan(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("rstd.math.kernels.fft: " ++ @typeName(T) ++ " is not a float type");
    return struct {
        n: usize,
        scratch_len: usize,
        kind: Kind,

        const Self = @This();
        const Kind = union(enum) { pack: cfftp.Cfftp(T), blue: bluestein.Bluestein(T), simd: pffft.Simd(T), vdsp: Vdsp(T, false), split: *split_.Split(T, Self) };

        /// Transforms one SIMD pass runs, a lane each: PocketFFT's `VLEN`
        /// (`std.simd.suggestVectorLength`) for f32 and f64, else 1.
        pub const vlen: usize = if (T == f32 or T == f64) std.simd.suggestVectorLength(T) orelse 1 else 1;
        const Lane = if (vlen > 1) @Vector(vlen, T) else T;

        pub fn init(allocator: Allocator, n: usize) fft.InitError!Self {
            if (n == 0) return error.ZeroLength;
            if (Vdsp(T, false).init(n)) |v| {
                // one gathered transform and the split input and output
                return .{ .n = n, .scratch_len = 3 * n, .kind = .{ .vdsp = v } };
            }
            if (split_.factor(n)) |n1| return initSplit(allocator, n, n1);
            return initOwn(allocator, n);
        }

        /// The four-step split of `n = n1 (n / n1)`, `n1` dividing `n`, its
        /// columns and rows `initOwn`'s plans (`split.zig`).
        pub fn initSplit(allocator: Allocator, n: usize, n1: usize) fft.InitError!Self {
            const s = try allocator.create(split_.Split(T, Self));
            errdefer allocator.destroy(s);
            s.* = try .init(allocator, n, n1);
            // one gathered transform and the split's work
            return .{ .n = n, .scratch_len = n + s.workLen(), .kind = .{ .split = s } };
        }

        /// `init` without vDSP or the split, `n > 0`: rstd's own transforms,
        /// chosen by `n` alone. `allocator` is an `Allocator`, or a `ComptimeAllocator`
        /// for `StaticPlan`.
        pub fn initOwn(allocator: anytype, n: usize) fft.InitError!Self {
            if (comptime pffft.takes(T)) {
                if (pffft.validSize(n, .complex)) {
                    const s = try pffft.Simd(T).init(allocator, n, .complex);
                    // one gathered transform and pffft's work buffer
                    return .{ .n = n, .scratch_len = 2 * n, .kind = .{ .simd = s } };
                }
            }
            // `pocketfft_c`'s choice
            const lpf = if (n < 50) 0 else util.largestPrimeFactor(n);
            if (lpf * lpf > n) blue: {
                const good = util.goodSizeComplex(2 * n - 1) orelse break :blue;
                const comp1 = util.costGuess(n);
                // fudge factor that appears to give good overall performance
                const comp2 = 2 * util.costGuess(good) * 1.5;
                if (comp2 >= comp1) break :blue;
                const b = bluestein.Bluestein(T).init(allocator, n) catch |e| switch (e) {
                    error.OutOfMemory => |x| return x,
                    error.TooLarge => break :blue,
                };
                // one gathered transform, then Bluestein's own
                return .{ .n = n, .scratch_len = n + b.scratchLen(), .kind = .{ .blue = b } };
            }
            const p = try cfftp.Cfftp(T).init(allocator, n);
            // one gathered transform and the ping-pong buffer
            return .{ .n = n, .scratch_len = 2 * n, .kind = .{ .pack = p } };
        }

        /// Whether vDSP runs this plan's transforms.
        pub fn routed(self: Self) bool {
            return self.kind == .vdsp;
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            switch (self.kind) {
                .split => |s| {
                    s.deinit(allocator);
                    allocator.destroy(s);
                },
                inline else => |*k| k.deinit(allocator),
            }
            self.* = undefined;
        }

        /// Scratch per transform, any layout. A batch runs as many transforms
        /// at once as the scratch holds, `lanes()` of them in one pass when it
        /// holds that many; the bits never depend on it.
        pub fn scratchLen(self: Self) usize {
            return self.scratch_len;
        }

        /// Transforms a batch runs together, a SIMD lane each, as
        /// PocketFFT's `general_nd`: `vlen` for the mixed radix and
        /// Bluestein's, else 1.
        pub fn lanes(self: Self) usize {
            return switch (self.kind) {
                .pack, .blue => vlen,
                .simd, .vdsp, .split => 1,
            };
        }

        pub fn transform(self: *const Self, io: Io, data: []C(T), scratch: []C(T), direction: Direction, layout: BatchLayout, normalization: Normalization) fft.TransformError!void {
            return self.transformFixed(null, io, data, scratch, direction, layout, normalization);
        }

        /// `out` and `in` must not overlap.
        pub fn transformInto(self: *const Self, io: Io, out: []C(T), in: []const C(T), scratch: []C(T), direction: Direction, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            return self.transformIntoFixed(null, io, out, in, scratch, direction, layouts, normalization);
        }

        /// `transform`; `fixed`, if not null, is `self` at comptime
        /// (`StaticPlan`'s), whose passes unroll.
        pub fn transformFixed(self: *const Self, comptime fixed: ?Self, io: Io, data: []C(T), scratch: []C(T), direction: Direction, layout: BatchLayout, normalization: Normalization) fft.TransformError!void {
            if (scratch.len < self.scratch_len) return error.SliceTooShort;
            try covers(data.len, self.n, layout);
            // each transform is gathered whole before it is written back
            try self.batch(fixed, io, data, data, scratch, direction, layout, layout, normalization);
        }

        /// `transformInto`, `fixed` as `transformFixed`'s.
        pub fn transformIntoFixed(self: *const Self, comptime fixed: ?Self, io: Io, out: []C(T), in: []const C(T), scratch: []C(T), direction: Direction, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            if (layouts.in.count != layouts.out.count) return error.CountMismatch;
            if (scratch.len < self.scratch_len) return error.SliceTooShort;
            try covers(in.len, self.n, layouts.in);
            try covers(out.len, self.n, layouts.out);
            try self.batch(fixed, io, out, in, scratch, direction, layouts.in, layouts.out, normalization);
        }

        /// The checked batch, through `io` (`batch.zig`).
        fn batch(self: *const Self, comptime fixed: ?Self, io: Io, out: []C(T), in: []const C(T), scratch: []C(T), direction: Direction, lin: BatchLayout, lout: BatchLayout, normalization: Normalization) Io.Cancelable!void {
            const n = self.n;
            const Ctx = struct {
                plan: *const Self,
                out: []C(T),
                in: []const C(T),
                scratch: []C(T),
                direction: Direction,
                lin: BatchLayout,
                lout: BatchLayout,
                din: usize,
                dout: usize,
                normalization: Normalization,

                fn one(c: *const @This(), k: usize, slot: usize) void {
                    const sl = c.plan.scratch_len;
                    const s = c.scratch[slot * sl ..][0..sl];
                    const buf = s[0..c.plan.n];
                    for (buf, 0..) |*b, i| b.* = c.in[k * c.din + i * c.lin.stride];
                    c.plan.run(fixed, buf, s[c.plan.n..], c.direction, c.normalization);
                    for (buf, 0..) |b, i| c.out[k * c.dout + i * c.lout.stride] = b;
                }

                /// Transforms `k0 ..` as the lanes of one pass, on slots
                /// `slot * vlen ..`.
                fn group(c: *const @This(), k0: usize, slot: usize) void {
                    const sl = c.plan.scratch_len * vlen;
                    const fwd = c.direction == .forward;
                    const lines: Lines = .{ .c = c, .k0 = k0 };
                    c.plan.execGroup(fixed, c.scratch[slot * sl ..][0..sl], lines, factor(T, c.plan.n, fwd, c.normalization), fwd);
                }

                const Me = @This();
                const Lines = struct {
                    c: *const Me,
                    k0: usize,

                    pub inline fn load(s: @This(), l: usize, i: usize) C(T) {
                        return s.c.in[(s.k0 + l) * s.c.din + i * s.c.lin.stride];
                    }
                    pub inline fn store(s: @This(), l: usize, i: usize, x: C(T)) void {
                        s.c.out[(s.k0 + l) * s.c.dout + i * s.c.lout.stride] = x;
                    }
                };
            };
            const ctx: Ctx = .{
                .plan = self,
                .out = out,
                .in = in,
                .scratch = scratch,
                .direction = direction,
                .lin = lin,
                .lout = lout,
                .din = lin.distance orelse (n * lin.stride),
                .dout = lout.distance orelse (n * lout.stride),
                .normalization = normalization,
            };
            if (self.kind == .split or self.threadsInside(lin.count)) return self.eachThrough(io, out, in, scratch, ctx.din, ctx.dout, direction, lin, lout, normalization);
            const slots = scratch.len / self.scratch_len;
            if (comptime vlen == 1) {
                try batch_.run(io, lin.count, slots, &ctx, Ctx.one);
            } else try batch_.runLanes(io, lin.count, slots, self.lanes(), &ctx, Ctx.group, Ctx.one);
        }

        /// A batch a transform at a time, each through `io`: a split plan's,
        /// or pffft's from `insideMin` (`threadsInside`).
        fn eachThrough(self: *const Self, io: Io, out: []C(T), in: []const C(T), scratch: []C(T), din: usize, dout: usize, direction: Direction, lin: BatchLayout, lout: BatchLayout, normalization: Normalization) Io.Cancelable!void {
            const n = self.n;
            const fwd = direction == .forward;
            const f = factor(T, n, fwd, normalization);
            const buf = scratch[0..n];
            for (0..lin.count) |k| {
                for (buf, 0..) |*b, i| b.* = in[k * din + i * lin.stride];
                try self.execThrough(io, buf, scratch[n..self.scratch_len], f, fwd);
                for (buf, 0..) |b, i| out[k * dout + i * lout.stride] = b;
            }
        }

        /// `vlen` transforms as the lanes of one mixed radix or Bluestein
        /// pass, `s` (`vlen * scratchLen()`) their scratch: lane `l`'s element
        /// `i` from `lines.load(l, i)`, back through `lines.store(l, i, x)`,
        /// as `general_nd`'s `copy_input` and `copy_output`; `fixed` as
        /// `transformFixed`'s.
        pub fn execGroup(self: *const Self, comptime fixed: ?Self, s: []C(T), lines: anytype, f: T, fwd: bool) void {
            if (comptime vlen > 1) self.lanePass(fixed, s, lines, f, fwd) else unreachable;
        }

        fn lanePass(self: *const Self, comptime fixed: ?Self, s: []C(T), lines: anytype, f: T, fwd: bool) void {
            const n = self.n;
            const v: cmplx.Ptr(Lane) = @ptrCast(s.ptr);
            const buf = v[0..n];
            for (buf, 0..) |*b, i| {
                var re: [vlen]T = undefined;
                var im: [vlen]T = undefined;
                inline for (0..vlen) |l| {
                    const x = lines.load(l, i);
                    re[l] = x.re;
                    im[l] = x.im;
                }
                b.* = .{ .re = re, .im = im };
            }
            if (fixed) |p| switch (p.kind) {
                .pack => |q| q.execUnrolledLanes(Lane, buf, v[n .. 2 * n], f, fwd),
                .blue => self.kind.blue.execLanes(Lane, buf, v[n..self.scratch_len], f, fwd),
                .simd, .vdsp, .split => unreachable,
            } else switch (self.kind) {
                .pack => |*q| q.execLanes(Lane, buf, v[n .. 2 * n], f, fwd),
                .blue => |*b| b.execLanes(Lane, buf, v[n..self.scratch_len], f, fwd),
                .simd, .vdsp, .split => unreachable,
            }
            for (buf, 0..) |b, i| {
                const re: [vlen]T = b.re;
                const im: [vlen]T = b.im;
                inline for (0..vlen) |l| lines.store(l, i, .{ .re = re[l], .im = im[l] });
            }
        }

        /// One contiguous transform in place, `rest` its working space.
        fn run(self: *const Self, comptime fixed: ?Self, c: []C(T), rest: []C(T), direction: Direction, normalization: Normalization) void {
            const fwd = direction == .forward;
            const f = factor(T, self.n, fwd, normalization);
            if (fixed) |p| p.execFixed(c, rest, f, fwd) else self.exec(c, rest, f, fwd);
        }

        /// `exec` for a comptime plan, the mixed radix passes unrolled.
        fn execFixed(comptime self: Self, c: []C(T), rest: []C(T), f: T, fwd: bool) void {
            switch (self.kind) {
                .pack => |p| p.execUnrolled(c, rest, f, fwd),
                .blue, .simd, .vdsp, .split => self.exec(c, rest, f, fwd),
            }
        }

        /// A comptime-built plan's tables as constants, so a global can hold it.
        pub fn freeze(comptime self: *Self) void {
            switch (self.kind) {
                .vdsp, .split => unreachable,
                inline else => |*k| k.freeze(),
            }
        }

        /// `exec` through `io`: a split plan's steps take its threads, and
        /// pffft's passes from `insideMin` (`threadsInside`), on one worker per
        /// fast physical core (`barrierCpuCount`): on the M6 all 12 ran at 0.01
        /// to 0.5 of its 6 fastest from 2^12 to 2^16 in one run of two (#1058).
        pub fn execThrough(self: *const Self, io: Io, c: []C(T), rest: []C(T), f: T, fwd: bool) Io.Cancelable!void {
            switch (self.kind) {
                .split => |s| try s.exec(io, c, rest, f, fwd),
                .simd => |*s| if (comptime pffft.takes(T)) {
                    if (!self.threadsInside(1)) return self.exec(c, rest, f, fwd);
                    const fl: [*]T = @ptrCast(c.ptr);
                    const w: u32 = @intCast(@min(threading.barrierCpuCount(), threading.chunks_max));
                    try s.transformThrough(io, w, w, fl, fl, @ptrCast(rest.ptr), fwd, true);
                    scale(T, c, f);
                } else unreachable,
                .pack => |*q| {
                    if (!self.threadsInside(1)) return self.exec(c, rest, f, fwd);
                    const w: u32 = @intCast(@min(threading.barrierCpuCount(), threading.chunks_max));
                    try q.execThrough(io, w, w, c, rest, f, fwd);
                },
                .blue, .vdsp => self.exec(c, rest, f, fwd),
            }
        }

        /// Whether a batch of `count` takes its threads inside each transform:
        /// pffft's from `insideMin`, with fewer transforms than cores.
        fn threadsInside(self: *const Self, count: usize) bool {
            const min = switch (self.kind) {
                .simd => insideMin(T),
                .pack => packInsideMin(T),
                .blue, .vdsp, .split => return false,
            };
            return self.n >= min and count < threading.cpuCount();
        }

        /// `c := f * FFT(c)`, one contiguous transform in place, `rest` (at
        /// least `scratchLen() - n`) its working space: for the transforms
        /// built on it (`trig_plan.zig`).
        pub fn exec(self: *const Self, c: []C(T), rest: []C(T), f: T, fwd: bool) void {
            switch (self.kind) {
                .pack => |*p| p.exec(c, rest, f, fwd),
                .blue => |*b| b.exec(c, rest, f, fwd),
                .simd => |*s| if (comptime pffft.takes(T)) {
                    const fl: [*]T = @ptrCast(c.ptr);
                    s.transform(fl, fl, @ptrCast(rest.ptr), fwd, true);
                    scale(T, c, f);
                } else unreachable,
                .vdsp => |*v| v.run(c, rest, fwd, f),
                // no `io`, so never `Canceled`
                .split => |s| s.exec(null, c, rest, f, fwd) catch unreachable,
            }
        }
    };
}

/// `c := f c`, unless `f` is 1.
fn scale(comptime T: type, c: []C(T), f: T) void {
    if (f != 1) for (c) |*x| {
        x.* = cmplx.scale(T, x.*, f);
    };
}

/// The scale by `normalization`: `1 / n` on the side it names, `1 / √n` both ways
/// for `ortho`.
pub fn factor(comptime T: type, n: usize, fwd: bool, normalization: fft.Normalization) T {
    const nf: T = @floatFromInt(n);
    return switch (normalization) {
        .backward => if (fwd) 1 else 1 / nf,
        .forward => if (fwd) 1 / nf else 1,
        .ortho => 1 / @sqrt(nf),
    };
}

/// A layout's last element, `(count - 1) distance + (len - 1) stride`, is in
/// a slice of `have`.
pub fn covers(have: usize, len: usize, layout: BatchLayout) error{SliceTooShort}!void {
    if (layout.count == 0) return;
    const dist = layout.distance orelse (std.math.mul(usize, len, layout.stride) catch return error.SliceTooShort);
    const a = std.math.mul(usize, layout.count - 1, dist) catch return error.SliceTooShort;
    const b = std.math.mul(usize, len - 1, layout.stride) catch return error.SliceTooShort;
    const last = std.math.add(usize, a, b) catch return error.SliceTooShort;
    if (last >= have) return error.SliceTooShort;
}
