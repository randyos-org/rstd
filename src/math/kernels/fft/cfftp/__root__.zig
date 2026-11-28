//! PocketFFT's `cfftp` (`pocketfft_hdronly.h`, cpp branch, commit 4d865cba,
//! BSD-3, LICENSE): the complex mixed-radix FFT (FFTPACK's): the length's
//! factors, their twiddles, and a pass per factor. `exec` takes its
//! ping-pong buffer from the caller, where PocketFFT allocates one;
//! `execLanes` runs a transform per lane of a vector, as `general_nd`.

const std = @import("std");
const mem = @import("../../../../mem.zig");
const cmplx = @import("../cmplx.zig");
const twiddle = @import("../twiddle.zig");
const passes = @import("passes.zig");
const passg_ = @import("passg.zig");
const ComptimeAllocator = @import("../ComptimeAllocator.zig");

const Allocator = std.mem.Allocator;
const C = cmplx.C;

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
            const P = passes.Passes(D);
            const ip = f.fct;
            const ido = self.length / (ip * l1);
            const tw = self.mem.ptr + f.tw;
            switch (ip) {
                4 => P.pass4(fwd, ido, l1, p1.*, p2.*, tw),
                8 => P.pass8(fwd, ido, l1, p1.*, p2.*, tw),
                2 => P.pass2(fwd, ido, l1, p1.*, p2.*, tw),
                3 => P.passOdd(3, fwd, ido, l1, p1.*, p2.*, tw),
                5 => P.passOdd(5, fwd, ido, l1, p1.*, p2.*, tw),
                7 => P.passOdd(7, fwd, ido, l1, p1.*, p2.*, tw),
                11 => P.passOdd(11, fwd, ido, l1, p1.*, p2.*, tw),
                else => {
                    passg_.passg(D, fwd, ido, ip, l1, p1.*, p2.*, tw, self.mem.ptr + f.tws);
                    mem.swap(cmplx.Ptr(D), p1, p2);
                },
            }
            mem.swap(cmplx.Ptr(D), p1, p2);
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
