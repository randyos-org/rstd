//! PocketFFT's `cfftp` (`pocketfft_hdronly.h`, cpp branch, commit 4d865cba,
//! BSD-3, LICENSE): the complex mixed-radix FFT (FFTPACK's): the length's
//! factors, their twiddles, and a pass per factor. `exec` takes its
//! ping-pong buffer from the caller, where PocketFFT allocates one;
//! `execLanes` runs a transform per lane of a vector, as `general_nd`;
//! `execThrough` a transform's passes through `io` (N175, #1057).

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const cmplx = @import("../cmplx.zig");
const twiddle = @import("../twiddle.zig");
const passes = @import("passes.zig");
const passg_ = @import("passg.zig");
const ComptimeAllocator = @import("../ComptimeAllocator.zig");
const runners = @import("../pffft/runner.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const C = cmplx.C;
const Range = passes.Range;

pub fn Cfftp(comptime T: type) type {
    return struct {
        length: usize,
        nfact: usize = 0,
        fact: [max_factors]Factor = undefined,
        /// Every factor's twiddles, `tw` and (past 11) `tws`.
        mem: []const C(T) = &.{},

        const Self = @This();
        /// A length's factors past the first are at least 2.
        const max_factors = @bitSizeOf(usize);
        const Factor = struct { fct: usize, tw: usize = 0, tws: usize = 0 };

        /// `al` is an `Allocator`, or a `ComptimeAllocator` for the static plans.
        pub fn init(al: anytype, length: usize) Allocator.Error!Self {
            var self: Self = .{ .length = length };
            if (length <= 1) return self;
            self.factorize();
            const m = try al.alloc(C(T), self.twsize());
            errdefer al.free(m);
            try self.compTwiddle(al, m);
            self.mem = m;
            return self;
        }

        pub fn deinit(self: *Self, al: anytype) void {
            al.free(self.mem);
            self.* = undefined;
        }

        /// A comptime-built plan's twiddles as a constant.
        pub fn freeze(comptime self: *Self) void {
            self.mem = ComptimeAllocator.freeze(C(T), .of(C(T)), self.mem);
        }

        /// `c := fct * FFT(c)`, `ch` (at least `length`) the ping-pong buffer.
        pub fn exec(self: *const Self, c: []C(T), ch: []C(T), fct: T, fwd: bool) void {
            self.execLanes(T, c, ch, fct, fwd);
        }

        /// `exec` on each lane of `D`, `T` or a vector of it (PocketFFT's
        /// `pass_all` on `cmplx<vtype_t<T>>`); a lane's bits are `exec`'s.
        pub fn execLanes(self: *const Self, comptime D: type, c: cmplx.Slice(D), ch: cmplx.Slice(D), fct: T, fwd: bool) void {
            if (fwd) self.passAll(D, true, c, ch, fct) else self.passAll(D, false, c, ch, fct);
        }

        /// `exec` for a comptime plan: a pass per factor, unrolled.
        pub fn execUnrolled(comptime self: Self, c: []C(T), ch: []C(T), fct: T, fwd: bool) void {
            execUnrolledLanes(self, T, c, ch, fct, fwd);
        }

        /// `execUnrolled` on each lane of `D`, as `execLanes`.
        pub fn execUnrolledLanes(comptime self: Self, comptime D: type, c: cmplx.Slice(D), ch: cmplx.Slice(D), fct: T, fwd: bool) void {
            if (fwd) passUnrolled(self, D, true, c, ch, fct) else passUnrolled(self, D, false, c, ch, fct);
        }

        /// `exec` through `io`: each pass in `parts` chunks of its rows, or
        /// with fewer rows than `parts` of its columns, on up to `workers`
        /// workers of `io`, a pass ending before the next starts; a factor
        /// past 11 (`passg`) on the caller. Every element sees `exec`'s
        /// operations, so the bits are `exec`'s at any worker count.
        pub fn execThrough(self: *const Self, io: Io, parts: usize, workers: u32, c: []C(T), ch: []C(T), fct: T, fwd: bool) Io.Cancelable!void {
            const t: runners.Threaded = .{ .io = io, .parts = parts, .workers = workers };
            if (fwd) try self.passThrough(true, t, c, ch, fct) else try self.passThrough(false, t, c, ch, fct);
        }

        fn passThrough(self: *const Self, comptime fwd: bool, runner: runners.Threaded, c: []C(T), ch: []C(T), fct: T) Io.Cancelable!void {
            if (self.length == 1) return finishOne(T, c, fct);
            var l1: usize = 1;
            var p1: cmplx.Ptr(T) = c.ptr;
            var p2: cmplx.Ptr(T) = ch.ptr;
            for (self.fact[0..self.nfact]) |f| {
                const ido = self.length / (f.fct * l1);
                if (f.fct > 11) {
                    self.pass(T, fwd, f, l1, &p1, &p2);
                } else {
                    const step: Step(fwd) = .{ .plan = self, .f = f, .l1 = l1, .ido = ido, .in = p1, .out = p2 };
                    if (l1 >= runner.parts or ido < 2) {
                        try runner.run(l1, step, Step(fwd).rows);
                    } else try runner.run(ido, step, Step(fwd).columns);
                    mem.swap(cmplx.Ptr(T), &p1, &p2);
                }
                l1 *= f.fct;
            }
            self.finish(T, c, ch, p1, fct);
        }

        /// One fixed-radix pass's operands, for `passThrough`'s runner.
        fn Step(comptime fwd: bool) type {
            return struct {
                plan: *const Self,
                f: Factor,
                l1: usize,
                ido: usize,
                in: cmplx.Ptr(T),
                out: cmplx.Ptr(T),

                fn rows(s: @This(), k0: usize, k1: usize) void {
                    s.plan.fixedPass(T, fwd, s.f, s.l1, s.in, s.out, .{ .k0 = k0, .k1 = k1, .i0 = 0, .i1 = s.ido });
                }

                fn columns(s: @This(), c0: usize, c1: usize) void {
                    s.plan.fixedPass(T, fwd, s.f, s.l1, s.in, s.out, .{ .k0 = 0, .k1 = s.l1, .i0 = c0, .i1 = c1 });
                }
            };
        }

        fn passAll(self: *const Self, comptime D: type, comptime fwd: bool, c: cmplx.Slice(D), ch: cmplx.Slice(D), fct: T) void {
            if (self.length == 1) return finishOne(D, c, fct);
            var l1: usize = 1;
            var p1: cmplx.Ptr(D) = c.ptr;
            var p2: cmplx.Ptr(D) = ch.ptr;
            for (self.fact[0..self.nfact]) |f| {
                self.pass(D, fwd, f, l1, &p1, &p2);
                l1 *= f.fct;
            }
            self.finish(D, c, ch, p1, fct);
        }

        fn passUnrolled(comptime self: Self, comptime D: type, comptime fwd: bool, c: cmplx.Slice(D), ch: cmplx.Slice(D), fct: T) void {
            if (self.length == 1) return finishOne(D, c, fct);
            var p1: cmplx.Ptr(D) = c.ptr;
            var p2: cmplx.Ptr(D) = ch.ptr;
            comptime var l1: usize = 1;
            inline for (self.fact[0..self.nfact]) |f| {
                self.pass(D, fwd, f, l1, &p1, &p2);
                l1 *= f.fct;
            }
            self.finish(D, c, ch, p1, fct);
        }

        /// Factor `f`'s pass from `p1` to `p2`, which then swap.
        inline fn pass(self: *const Self, comptime D: type, comptime fwd: bool, f: Factor, l1: usize, p1: *cmplx.Ptr(D), p2: *cmplx.Ptr(D)) void {
            const ip = f.fct;
            const ido = self.length / (ip * l1);
            if (ip > 11) {
                passg_.passg(D, fwd, ido, ip, l1, p1.*, p2.*, self.mem.ptr + f.tw, self.mem.ptr + f.tws);
                mem.swap(cmplx.Ptr(D), p1, p2);
            } else self.fixedPass(D, fwd, f, l1, p1.*, p2.*, .all(l1, ido));
            mem.swap(cmplx.Ptr(D), p1, p2);
        }

        /// Factor `f`'s pass (2 to 11) from `in` to `out`, over range `r`.
        inline fn fixedPass(self: *const Self, comptime D: type, comptime fwd: bool, f: Factor, l1: usize, in: cmplx.Ptr(D), out: cmplx.Ptr(D), r: Range) void {
            const P = passes.Passes(D);
            const ido = self.length / (f.fct * l1);
            const tw = self.mem.ptr + f.tw;
            switch (f.fct) {
                4 => P.pass4(fwd, ido, l1, in, out, tw, r),
                8 => P.pass8(fwd, ido, l1, in, out, tw, r),
                2 => P.pass2(fwd, ido, l1, in, out, tw, r),
                3 => P.passOdd(3, fwd, ido, l1, in, out, tw, r),
                5 => P.passOdd(5, fwd, ido, l1, in, out, tw, r),
                7 => P.passOdd(7, fwd, ido, l1, in, out, tw, r),
                11 => P.passOdd(11, fwd, ido, l1, in, out, tw, r),
                else => unreachable,
            }
        }

        /// A length of 1: only the scale.
        fn finishOne(comptime D: type, c: cmplx.Slice(D), fct: T) void {
            c[0] = cmplx.scale(D, c[0], fct);
        }

        /// The result to `c` if the passes left it in `ch`, times `fct`.
        fn finish(self: *const Self, comptime D: type, c: cmplx.Slice(D), ch: cmplx.Slice(D), p1: cmplx.Ptr(D), fct: T) void {
            const len = self.length;
            if (p1 != c.ptr) {
                if (fct != 1) {
                    for (c, ch[0..len]) |*x, y| x.* = cmplx.scale(D, y, fct);
                } else @memcpy(c, p1[0..len]);
            } else if (fct != 1) {
                for (c) |*x| x.* = cmplx.scale(D, x.*, fct);
            }
        }

        fn addFactor(self: *Self, f: usize) void {
            self.fact[self.nfact] = .{ .fct = f };
            self.nfact += 1;
        }

        fn factorize(self: *Self) void {
            var len = self.length;
            while (len & 7 == 0) {
                self.addFactor(8);
                len >>= 3;
            }
            while (len & 3 == 0) {
                self.addFactor(4);
                len >>= 2;
            }
            if (len & 1 == 0) {
                len >>= 1;
                // factor 2 should be at the front of the factor list
                self.addFactor(2);
                mem.swap(usize, &self.fact[0].fct, &self.fact[self.nfact - 1].fct);
            }
            var divisor: usize = 3;
            while (divisor * divisor <= len) : (divisor += 2) {
                while (len % divisor == 0) {
                    self.addFactor(divisor);
                    len /= divisor;
                }
            }
            if (len > 1) self.addFactor(len);
        }

        fn twsize(self: *const Self) usize {
            var size: usize = 0;
            var l1: usize = 1;
            for (self.fact[0..self.nfact]) |f| {
                const ido = self.length / (l1 * f.fct);
                size += (f.fct - 1) * (ido - 1);
                if (f.fct > 11) size += f.fct;
                l1 *= f.fct;
            }
            return size;
        }

        fn compTwiddle(self: *Self, al: anytype, m: []C(T)) Allocator.Error!void {
            var tw = try twiddle.Twiddles(T).init(al, self.length);
            defer tw.deinit(al);
            var l1: usize = 1;
            var ofs: usize = 0;
            for (self.fact[0..self.nfact]) |*f| {
                const ip = f.fct;
                const ido = self.length / (l1 * ip);
                f.tw = ofs;
                ofs += (ip - 1) * (ido - 1);
                for (1..ip) |j| for (1..ido) |i| {
                    m[f.tw + (j - 1) * (ido - 1) + i - 1] = tw.at(j * l1 * i);
                };
                if (ip > 11) {
                    f.tws = ofs;
                    ofs += ip;
                    for (0..ip) |j| m[f.tws + j] = tw.at(j * l1 * ido);
                }
                l1 *= ip;
            }
        }
    };
}
