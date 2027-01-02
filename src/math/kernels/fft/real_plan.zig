//! `fft.RealPlan`: `n` reals to the `n / 2 + 1` values of the half spectrum
//! (NumPy's `rfft`) and back, PocketFFT's `pocketfft_r`
//! (`pocketfft_hdronly.h`, cpp branch, commit 4d865cba, BSD-3, LICENSE):
//! `rfftp/` unless its cost model prefers Bluestein's on complex values,
//! through FFTPACK's halfcomplex order either way. For f32 and f64 at
//! pffft's sizes (`n = 32 2^a 3^b 5^c`, at most `2^26`), pffft's SIMD
//! instead (`pffft/`; f64 as `pffft_double.c`, #151), which alone has the
//! unordered forms. On macOS, vDSP's `f32` and `f64` lengths go to vDSP
//! where it ran faster (`vdsp.faster`, issues #155, #856), on the M6 some of
//! pffft's sizes too (`f32`, #968), on the Intel Mac others (`f32`, `f64`,
//! #981), the plan keeping pffft's setup there for
//! the unordered forms. An even `n` whose half has a prime
//! factor past 11 runs on `Plan`'s split of `n / 2` (`half.zig`, #911), an odd
//! `n` with a prime factor from 127 on the split of `n` (#922). A
//! batch runs through `io` (`batch.zig`), its mixed radix and Bluestein
//! transforms a SIMD lane each, `vlen` at a time, as `general_r2c` (#915,
//! #916); pffft's from `insideMin`, with fewer transforms than cores, run
//! their passes through `io` (`pffft/runner.zig`, #1056).

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;
const cmplx = @import("cmplx.zig");
const util = @import("util.zig");
const complex_plan = @import("plan.zig");
const rfftp = @import("rfftp/__root__.zig");
const bluestein = @import("bluestein.zig");
const pffft = @import("pffft/__root__.zig");
const vdsp = @import("vdsp.zig");
const batch = @import("batch.zig");
const half_ = @import("half.zig");
const threading = @import("../blas/threading/__root__.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const C = cmplx.C;
const BatchLayout = fft.BatchLayout;
const BatchLayouts = fft.BatchLayouts;
const Normalization = fft.Normalization;
const Vdsp = vdsp.Vdsp;

/// The least `n` whose pffft transforms take a batch's threads inside, when
/// it has fewer transforms than cores (N174, #1056): on the Intel Mac (one
/// transform, 6 workers against one thread) `f32` ran at 0.79 of one thread
/// at 2^13 and 1.22 at 2^14, `f64` at 0.71 at 2^12 and 1.08 at 2^13; past
/// L3 (2^21 `f32`) 1.1 to 1.2. The complex transform's minimum (`plan.zig`).
pub fn insideMin(comptime T: type) usize {
    return if (T == f32) 1 << 14 else 1 << 13;
}

pub fn RealPlan(comptime T: type) type {
    if (@typeInfo(T) != .float) @compileError("rstd.math.kernels.fft: " ++ @typeName(T) ++ " is not a float type");
    return struct {
        n: usize,
        scratch_len: usize,
        kind: Kind,

        const Self = @This();
        const Kind = union(enum) { pack: rfftp.Rfftp(T), blue: bluestein.Bluestein(T), simd: pffft.Simd(T), vdsp: Routed, half: *half_.Half(T) };

        /// vDSP's setup, and at pffft's sizes pffft's for the unordered forms.
        const Routed = struct {
            v: Vdsp(T, true),
            unordered: ?pffft.Simd(T),

            fn deinit(r: *Routed, allocator: Allocator) void {
                if (r.unordered) |*s| s.deinit(allocator);
                r.v.deinit(allocator);
            }
        };

        /// Transforms one SIMD pass runs, a lane each: `Plan`'s `vlen`.
        pub const vlen = complex_plan.Plan(T).vlen;
        const Lane = if (vlen > 1) @Vector(vlen, T) else T;

        pub fn init(allocator: Allocator, n: usize) fft.InitError!Self {
            if (n == 0) return error.ZeroLength;
            if (Vdsp(T, true).init(n)) |v| {
                var r: Routed = .{ .v = v, .unordered = null };
                errdefer r.v.deinit(allocator);
                if (comptime pffft.takes(T)) {
                    if (pffft.validSize(n, .real)) r.unordered = try pffft.Simd(T).init(allocator, n, .real);
                }
                // the gathered reals and the split input and output
                return .{ .n = n, .scratch_len = 3 * n, .kind = .{ .vdsp = r } };
            }
            if (half_.takes(n)) return initHalf(allocator, n);
            return initOwn(allocator, n);
        }

        /// `n` on `Plan`'s split of `n / 2`, or of an odd `n`, `half.takes(n)` (`half.zig`).
        pub fn initHalf(allocator: Allocator, n: usize) fft.InitError!Self {
            const h = try allocator.create(half_.Half(T));
            errdefer allocator.destroy(h);
            h.* = try .init(allocator, n);
            // the gathered reals and the half's work
            return .{ .n = n, .scratch_len = n + h.restLen(), .kind = .{ .half = h } };
        }

        /// `init` without vDSP or the split, `n > 0`: rstd's own transforms,
        /// chosen by `n` alone. `allocator` is an `Allocator`, or a `ComptimeAllocator`
        /// for `StaticRealPlan`.
        pub fn initOwn(allocator: anytype, n: usize) fft.InitError!Self {
            if (comptime pffft.takes(T)) {
                if (pffft.validSize(n, .real)) {
                    const s = try pffft.Simd(T).init(allocator, n, .real);
                    // the gathered reals and pffft's work buffer
                    return .{ .n = n, .scratch_len = 2 * n, .kind = .{ .simd = s } };
                }
            }
            // `pocketfft_r`'s choice
            const lpf = if (n < 50) 0 else util.largestPrimeFactor(n);
            if (lpf * lpf > n) blue: {
                const good = util.goodSizeComplex(2 * n - 1) orelse break :blue;
                const comp1 = 0.5 * util.costGuess(n);
                // fudge factor that appears to give good overall performance
                const comp2 = 2 * util.costGuess(good) * 1.5;
                if (comp2 >= comp1) break :blue;
                const b = bluestein.Bluestein(T).init(allocator, n) catch |e| switch (e) {
                    error.OutOfMemory => |x| return x,
                    error.TooLarge => break :blue,
                };
                // the gathered reals, then Bluestein's complex scratch as reals
                return .{ .n = n, .scratch_len = n + 2 * b.realScratchLen(), .kind = .{ .blue = b } };
            }
            const p = try rfftp.Rfftp(T).init(allocator, n);
            // the gathered reals and the ping-pong buffer
            return .{ .n = n, .scratch_len = 2 * n, .kind = .{ .pack = p } };
        }

        /// Whether vDSP runs this plan's transforms.
        pub fn routed(self: Self) bool {
            return self.kind == .vdsp;
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            switch (self.kind) {
                .half => |h| {
                    h.deinit(allocator);
                    allocator.destroy(h);
                },
                inline else => |*k| k.deinit(allocator),
            }
            self.* = undefined;
        }

        /// Scratch per transform, as `Plan`'s.
        pub fn scratchLen(self: Self) usize {
            return self.scratch_len;
        }

        /// Transforms a batch runs together, a SIMD lane each, as
        /// PocketFFT's `general_r2c`: `vlen` for the mixed radix and
        /// Bluestein's, else 1.
        pub fn lanes(self: Self) usize {
            return switch (self.kind) {
                .pack, .blue => vlen,
                .simd, .vdsp, .half => 1,
            };
        }

        pub fn forward(self: *const Self, io: Io, out: []C(T), in: []const T, scratch: []T, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            return self.forwardFixed(null, io, out, in, scratch, layouts, normalization);
        }

        /// Reads only the half spectrum; the imaginary parts at 0 (and at
        /// `n / 2` for even `n`) are ignored, as NumPy's `irfft`.
        pub fn backward(self: *const Self, io: Io, out: []T, in: []const C(T), scratch: []T, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            return self.backwardFixed(null, io, out, in, scratch, layouts, normalization);
        }

        /// `forward`; `fixed`, if not null, is `self` at comptime
        /// (`StaticRealPlan`'s), whose passes unroll.
        pub fn forwardFixed(self: *const Self, comptime fixed: ?Self, io: Io, out: []C(T), in: []const T, scratch: []T, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            if (layouts.in.count != layouts.out.count) return error.CountMismatch;
            const n = self.n;
            const m = n / 2 + 1;
            if (scratch.len < self.scratch_len) return error.SliceTooShort;
            try complex_plan.covers(in.len, n, layouts.in);
            try complex_plan.covers(out.len, m, layouts.out);
            const Ctx = struct {
                plan: *const Self,
                out: []C(T),
                in: []const T,
                scratch: []T,
                lin: BatchLayout,
                lout: BatchLayout,
                din: usize,
                dout: usize,
                f: T,

                fn one(c: *const @This(), k: usize, slot: usize) void {
                    const p = c.plan;
                    const sl = p.scratch_len;
                    const s = c.scratch[slot * sl ..][0..sl];
                    const buf = s[0..p.n];
                    c.load(k, buf);
                    p.step(fixed, buf, s[p.n..], c.f, true);
                    c.store(k, buf);
                }

                /// Transforms `k0 ..` as the lanes of one pass, on slots `slot * vlen ..`.
                fn group(c: *const @This(), k0: usize, slot: usize) void {
                    const sl = c.plan.scratch_len * vlen;
                    c.plan.execGroup(fixed, c.scratch[slot * sl ..][0..sl], Group(@This()){ .c = c, .k0 = k0 }, c.f, true);
                }

                pub fn load(c: *const @This(), k: usize, buf: []T) void {
                    for (buf, 0..) |*b, i| b.* = c.in[k * c.din + i * c.lin.stride];
                }

                /// The halfcomplex order to the half spectrum.
                pub fn store(c: *const @This(), k: usize, buf: []const T) void {
                    const o = c.out[k * c.dout ..];
                    const st = c.lout.stride;
                    for (0..buf.len / 2 + 1) |j| o[j * st] = halfValue(T, buf, j);
                }
            };
            const ctx: Ctx = .{
                .plan = self,
                .out = out,
                .in = in,
                .scratch = scratch,
                .lin = layouts.in,
                .lout = layouts.out,
                .din = layouts.in.distance orelse (n * layouts.in.stride),
                .dout = layouts.out.distance orelse (m * layouts.out.stride),
                .f = complex_plan.factor(T, n, true, normalization),
            };
            if (self.kind == .half) return self.halfBatch(io, &ctx, true);
            if (self.threadsInside(layouts.in.count)) return self.eachThrough(io, &ctx, true);
            try self.runBatch(io, layouts.in.count, scratch.len / self.scratch_len, &ctx, Ctx);
        }

        /// `backward`, `fixed` as `forwardFixed`'s.
        pub fn backwardFixed(self: *const Self, comptime fixed: ?Self, io: Io, out: []T, in: []const C(T), scratch: []T, layouts: BatchLayouts, normalization: Normalization) fft.TransformIntoError!void {
            if (layouts.in.count != layouts.out.count) return error.CountMismatch;
            const n = self.n;
            const m = n / 2 + 1;
            if (scratch.len < self.scratch_len) return error.SliceTooShort;
            try complex_plan.covers(in.len, m, layouts.in);
            try complex_plan.covers(out.len, n, layouts.out);
            const Ctx = struct {
                plan: *const Self,
                out: []T,
                in: []const C(T),
                scratch: []T,
                lin: BatchLayout,
                lout: BatchLayout,
                din: usize,
                dout: usize,
                f: T,

                fn one(c: *const @This(), k: usize, slot: usize) void {
                    const p = c.plan;
                    const sl = p.scratch_len;
                    const s = c.scratch[slot * sl ..][0..sl];
                    const buf = s[0..p.n];
                    c.load(k, buf);
                    p.step(fixed, buf, s[p.n..], c.f, false);
                    c.store(k, buf);
                }

                /// Transforms `k0 ..` as the lanes of one pass, on slots `slot * vlen ..`.
                fn group(c: *const @This(), k0: usize, slot: usize) void {
                    const sl = c.plan.scratch_len * vlen;
                    c.plan.execGroup(fixed, c.scratch[slot * sl ..][0..sl], Group(@This()){ .c = c, .k0 = k0 }, c.f, false);
                }

                /// The half spectrum to the halfcomplex order.
                pub fn load(c: *const @This(), k: usize, buf: []T) void {
                    const h = c.in[k * c.din ..];
                    const st = c.lin.stride;
                    buf[0] = h[0].re;
                    for (1..buf.len / 2 + 1) |j| {
                        buf[2 * j - 1] = h[j * st].re;
                        if (2 * j < buf.len) buf[2 * j] = h[j * st].im;
                    }
                }

                pub fn store(c: *const @This(), k: usize, buf: []const T) void {
                    for (buf, 0..) |b, i| c.out[k * c.dout + i * c.lout.stride] = b;
                }
            };
            const ctx: Ctx = .{
                .plan = self,
                .out = out,
                .in = in,
                .scratch = scratch,
                .lin = layouts.in,
                .lout = layouts.out,
                .din = layouts.in.distance orelse (m * layouts.in.stride),
                .dout = layouts.out.distance orelse (n * layouts.out.stride),
                .f = complex_plan.factor(T, n, false, normalization),
            };
            if (self.kind == .half) return self.halfBatch(io, &ctx, false);
            if (self.threadsInside(layouts.in.count)) return self.eachThrough(io, &ctx, false);
            try self.runBatch(io, layouts.in.count, scratch.len / self.scratch_len, &ctx, Ctx);
        }

        /// A half plan's batch: a transform at a time, each through `io`.
        fn halfBatch(self: *const Self, io: Io, ctx: anytype, fwd: bool) Io.Cancelable!void {
            const buf = ctx.scratch[0..self.n];
            for (0..ctx.lin.count) |k| {
                ctx.load(k, buf);
                try self.kind.half.exec(io, buf, ctx.scratch[self.n..self.scratch_len], ctx.f, fwd);
                ctx.store(k, buf);
            }
        }

        /// A batch a transform at a time, pffft's passes through `io`
        /// (`threadsInside`).
        fn eachThrough(self: *const Self, io: Io, ctx: anytype, fwd: bool) Io.Cancelable!void {
            const buf = ctx.scratch[0..self.n];
            for (0..ctx.lin.count) |k| {
                ctx.load(k, buf);
                try self.runOn(io, buf, ctx.scratch[self.n..self.scratch_len], ctx.f, fwd);
                ctx.store(k, buf);
            }
        }

        /// Whether a batch of `count` takes its threads inside each transform:
        /// pffft's from `insideMin`, with fewer transforms than cores (N174).
        fn threadsInside(self: *const Self, count: usize) bool {
            return self.kind == .simd and self.n >= insideMin(T) and count < threading.cpuCount();
        }

        /// A batch through `io` (`batch.zig`), `lanes()` transforms a pass
        /// while whole groups are left.
        fn runBatch(self: *const Self, io: Io, count: usize, slots: usize, ctx: anytype, comptime Ctx: type) Io.Cancelable!void {
            if (comptime vlen == 1) return batch.run(io, count, slots, ctx, Ctx.one);
            return batch.runLanes(io, count, slots, self.lanes(), ctx, Ctx.group, Ctx.one);
        }

        /// A batch's transforms `k0 ..` as `execGroup`'s lanes.
        fn Group(comptime Ctx: type) type {
            return struct {
                c: *const Ctx,
                k0: usize,

                pub inline fn load(g: @This(), l: usize, buf: []T) void {
                    g.c.load(g.k0 + l, buf);
                }
                pub inline fn store(g: @This(), l: usize, buf: []const T) void {
                    g.c.store(g.k0 + l, buf);
                }
            };
        }

        /// `vlen` transforms as the lanes of one mixed radix or Bluestein
        /// pass, `s` (`vlen * scratchLen()`) their scratch: lane `l`'s `n`
        /// reals (the halfcomplex order backward) from `lines.load(l, buf)`,
        /// its result back through `lines.store(l, buf)`, as `general_r2c`'s
        /// `copy_input` and `copy_output`; `fixed` as `forwardFixed`'s.
        pub fn execGroup(self: *const Self, comptime fixed: ?Self, s: []T, lines: anytype, f: T, fwd: bool) void {
            if (comptime vlen > 1) self.lanePass(fixed, s, lines, f, fwd) else unreachable;
        }

        fn lanePass(self: *const Self, comptime fixed: ?Self, s: []T, lines: anytype, f: T, fwd: bool) void {
            const n = self.n;
            // the lanes one after another here, then the ping-pong buffer
            const flat = s[n * vlen .. 2 * n * vlen];
            const v: [*]align(@alignOf(T)) Lane = @ptrCast(s.ptr);
            const buf = v[0..n];
            const ch: [*]align(@alignOf(T)) Lane = @ptrCast(flat.ptr);
            for (0..vlen) |l| lines.load(l, flat[l * n ..][0..n]);
            for (buf, 0..) |*b, i| {
                var x: [vlen]T = undefined;
                inline for (0..vlen) |l| x[l] = flat[l * n + i];
                b.* = x;
            }
            // Bluestein's complex scratch past the lanes' reals
            const cs: cmplx.Ptr(Lane) = @ptrCast(flat.ptr);
            const cl = (self.scratch_len - n) / 2;
            if (fixed) |p| switch (p.kind) {
                .pack => |q| q.execUnrolledLanes(Lane, buf, ch[0..n], f, fwd),
                .blue => self.kind.blue.execRealLanes(Lane, buf, cs[0..cl], f, fwd),
                .simd, .vdsp, .half => unreachable,
            } else switch (self.kind) {
                .pack => |*q| q.execLanes(Lane, buf, ch[0..n], f, fwd),
                .blue => |*b| b.execRealLanes(Lane, buf, cs[0..cl], f, fwd),
                .simd, .vdsp, .half => unreachable,
            }
            for (buf, 0..) |b, i| {
                const x: [vlen]T = b;
                inline for (0..vlen) |l| flat[l * n + i] = x[l];
            }
            for (0..vlen) |l| lines.store(l, flat[l * n ..][0..n]);
        }

        /// `run`, or for a comptime plan with the mixed radix passes unrolled.
        fn step(self: *const Self, comptime fixed: ?Self, buf: []T, rest: []T, f: T, fwd: bool) void {
            if (fixed) |q| switch (q.kind) {
                .pack => |p| p.execUnrolled(buf, rest[0..q.n], f, fwd),
                .blue, .simd, .vdsp, .half => self.run(buf, rest, f, fwd),
            } else self.run(buf, rest, f, fwd);
        }

        /// A comptime-built plan's tables as constants, so a global can hold it.
        pub fn freeze(comptime self: *Self) void {
            switch (self.kind) {
                .vdsp, .half => unreachable,
                inline else => |*k| k.freeze(),
            }
        }

        /// One transform of `buf` (`n` long) in the halfcomplex order, scaled
        /// by `f`, `rest` (at least `scratchLen() - n`) its space; for the
        /// transforms built on it too (`trig_plan.zig`).
        pub fn run(self: *const Self, buf: []T, rest: []T, f: T, fwd: bool) void {
            // no `io`, so never `Canceled`
            self.runOn(null, buf, rest, f, fwd) catch unreachable;
        }

        /// `run`, pffft's passes through `io` if given.
        fn runOn(self: *const Self, io: ?Io, buf: []T, rest: []T, f: T, fwd: bool) Io.Cancelable!void {
            switch (self.kind) {
                .pack => |*p| p.exec(buf, rest[0..self.n], f, fwd),
                .blue => |*b| {
                    // the reals' storage, as complex values
                    const bytes = std.mem.sliceAsBytes(rest);
                    const cs: []C(T) = @alignCast(std.mem.bytesAsSlice(C(T), bytes[0 .. bytes.len / @sizeOf(C(T)) * @sizeOf(C(T))]));
                    b.execReal(buf, cs, f, fwd);
                },
                .simd => |*s| if (comptime pffft.takes(T)) {
                    const n = self.n;
                    if (fwd) {
                        try pffftTransform(s, io, buf.ptr, rest.ptr, true);
                        // pffft's `r0, r(n/2), r1, i1, ...` to the halfcomplex order
                        const nyquist = buf[1];
                        @memmove(buf[1 .. n - 1], buf[2..n]);
                        buf[n - 1] = nyquist;
                    } else {
                        const nyquist = buf[n - 1];
                        @memmove(buf[2..n], buf[1 .. n - 1]);
                        buf[1] = nyquist;
                        try pffftTransform(s, io, buf.ptr, rest.ptr, false);
                    }
                    if (f != 1) for (buf) |*x| {
                        x.* *= f;
                    };
                } else unreachable,
                .vdsp => |*r| r.v.runReal(buf, rest, fwd, f),
                .half => |h| try h.exec(io, buf, rest, f, fwd),
            }
        }

        /// pffft's ordered transform of `buf` in place, through `io` if given.
        fn pffftTransform(s: *const pffft.Simd(T), io: ?Io, buf: [*]T, rest: [*]T, fwd: bool) Io.Cancelable!void {
            const x = io orelse return s.transform(buf, buf, rest, fwd, true);
            const w: u32 = @intCast(@min(threading.barrierCpuCount(), threading.chunks_max));
            return s.transformThrough(x, w, w, buf, buf, rest, fwd, true);
        }

        /// pffft's setup, which alone has the unordered forms.
        fn unordered(self: *const Self) error{UnsupportedSize}!*const pffft.Simd(T) {
            return switch (self.kind) {
                .simd => |*s| s,
                .vdsp => |*r| if (r.unordered) |*s| s else error.UnsupportedSize,
                .pack, .blue, .half => error.UnsupportedSize,
            };
        }

        /// The spectrum as `n` reals in the plan's own order (pffft's), for
        /// fast convolution: no reordering either way. Unnormalized. `out`
        /// may be `in`; the scratch overlaps neither.
        pub fn forwardUnordered(self: *const Self, out: []T, in: []const T, scratch: []T) fft.UnorderedError!void {
            if (comptime !pffft.takes(T)) return error.UnsupportedType;
            const s = try self.unordered();
            if (out.len < self.n or in.len < self.n or scratch.len < self.scratch_len) return error.SliceTooShort;
            s.transform(in.ptr, out.ptr, scratch.ptr, true, false);
        }

        /// `acc += scale * a * b`, element-wise in the unordered spectrum.
        /// `scale` 1 / n makes a round trip a circular convolution. The
        /// three may alias.
        pub fn convolveAccumulate(self: *const Self, acc: []T, a: []const T, b: []const T, scale: T) fft.UnorderedError!void {
            if (comptime !pffft.takes(T)) return error.UnsupportedType;
            const s = try self.unordered();
            if (acc.len < self.n or a.len < self.n or b.len < self.n) return error.SliceTooShort;
            s.convolveAccumulate(a.ptr, b.ptr, acc.ptr, scale);
        }

        /// `forwardUnordered` undone. Unnormalized.
        pub fn backwardUnordered(self: *const Self, out: []T, in: []const T, scratch: []T) fft.UnorderedError!void {
            if (comptime !pffft.takes(T)) return error.UnsupportedType;
            const s = try self.unordered();
            if (out.len < self.n or in.len < self.n or scratch.len < self.scratch_len) return error.SliceTooShort;
            s.transform(in.ptr, out.ptr, scratch.ptr, false, false);
        }
    };
}

/// Value `j` of the half spectrum of `buf`, `n` reals in the halfcomplex order.
pub fn halfValue(comptime T: type, buf: []const T, j: usize) C(T) {
    if (j == 0) return .{ .re = buf[0], .im = 0 };
    return .{ .re = buf[2 * j - 1], .im = if (2 * j < buf.len) buf[2 * j] else 0 };
}
