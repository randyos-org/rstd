//! PocketFFT's `rfftp` (`pocketfft_hdronly.h`, cpp branch, commit 4d865cba,
//! BSD-3, LICENSE): FFTPACK's real FFT, `n` reals to the halfcomplex order
//! `r0, r1, i1, r2, i2, ...` (`r(n/2)` last for even `n`) and back. `exec`
//! takes its ping-pong buffer from the caller, where PocketFFT allocates one;
//! `execLanes` runs a transform per lane of a vector, as `general_r2c`.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const twiddle = @import("../twiddle.zig");
const forward = @import("forward.zig");
const backward = @import("backward.zig");
const general = @import("general.zig");
const ix = @import("ix.zig");
const ComptimeAllocator = @import("../ComptimeAllocator.zig");

const Allocator = std.mem.Allocator;

/// `D` values at its float's alignment: a vector's lanes gathered into a
/// float buffer.
pub fn Slice(comptime D: type) type {
    return []align(@alignOf(ix.Scalar(D))) D;
}

pub fn Rfftp(comptime T: type) type {
    return struct {
        length: usize,
        nfact: usize = 0,
        fact: [max_factors]Factor = undefined,
        /// Every factor's twiddles, `tw` and (past 5) `tws`.
        mem: []const T = &.{},

        const Self = @This();
        const max_factors = @bitSizeOf(usize);
        const Factor = struct { fct: usize, tw: usize = 0, tws: usize = 0 };

        /// `al` is an `Allocator`, or a `ComptimeAllocator` for the static plans.
        pub fn init(al: anytype, length: usize) Allocator.Error!Self {
            var self: Self = .{ .length = length };
            if (length <= 1) return self;
            self.factorize();
            const m = try al.alloc(T, self.twsize());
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
            self.mem = ComptimeAllocator.freeze(T, .of(T), self.mem);
        }

        /// `c := fct * FFT(c)`: real to halfcomplex (`r2hc`) or back; `ch` (at
        /// least `length`) the ping-pong buffer.
        pub fn exec(self: *const Self, c: []T, ch: []T, fct: T, r2hc: bool) void {
            self.execLanes(T, c, ch, fct, r2hc);
        }

        /// `exec` on each lane of `D`, `T` or a vector of it (PocketFFT's
        /// `exec` on `vtype_t<T>`, as `general_r2c`); a lane's bits are
        /// `exec`'s.
        pub fn execLanes(self: *const Self, comptime D: type, c: Slice(D), ch: Slice(D), fct: T, r2hc: bool) void {
            if (self.length == 1) return finishOne(D, c, fct);
            const nf = self.nfact;
            var p1: ix.Ptr(D) = c.ptr;
            var p2: ix.Ptr(D) = ch.ptr;
            if (r2hc) {
                var l1 = self.length;
                for (0..nf) |k1| {
                    const f = self.fact[nf - k1 - 1];
                    l1 /= f.fct;
                    self.passForward(D, f, l1, &p1, &p2);
                }
            } else {
                var l1: usize = 1;
                for (self.fact[0..nf]) |f| {
                    self.passBackward(D, f, l1, &p1, &p2);
                    l1 *= f.fct;
                }
            }
            self.finish(D, c, p1, fct);
        }

        /// `exec` for a comptime plan: a pass per factor, unrolled.
        pub fn execUnrolled(comptime self: Self, c: []T, ch: []T, fct: T, r2hc: bool) void {
            execUnrolledLanes(self, T, c, ch, fct, r2hc);
        }

        /// `execUnrolled` on each lane of `D`, as `execLanes`.
        pub fn execUnrolledLanes(comptime self: Self, comptime D: type, c: Slice(D), ch: Slice(D), fct: T, r2hc: bool) void {
            if (self.length == 1) return finishOne(D, c, fct);
            const nf = self.nfact;
            var p1: ix.Ptr(D) = c.ptr;
            var p2: ix.Ptr(D) = ch.ptr;
            if (r2hc) {
                comptime var l1 = self.length;
                inline for (0..nf) |k1| {
                    const f = self.fact[nf - k1 - 1];
                    l1 /= f.fct;
                    self.passForward(D, f, l1, &p1, &p2);
                }
            } else {
                comptime var l1: usize = 1;
                inline for (self.fact[0..nf]) |f| {
                    self.passBackward(D, f, l1, &p1, &p2);
                    l1 *= f.fct;
                }
            }
            self.finish(D, c, p1, fct);
        }

        /// Factor `f`'s real-to-halfcomplex pass from `p1` to `p2`, which then swap.
        inline fn passForward(self: *const Self, comptime D: type, f: Factor, l1: usize, p1: *ix.Ptr(D), p2: *ix.Ptr(D)) void {
            const P = forward.Forward(D);
            const ip = f.fct;
            const ido = self.length / (ip * l1);
            const tw = self.mem.ptr + f.tw;
            switch (ip) {
                4 => P.radf4(ido, l1, p1.*, p2.*, tw),
                2 => P.radf2(ido, l1, p1.*, p2.*, tw),
                3 => P.radf3(ido, l1, p1.*, p2.*, tw),
                5 => P.radf5(ido, l1, p1.*, p2.*, tw),
                else => {
                    general.radfg(D, ido, ip, l1, p1.*, p2.*, tw, self.mem.ptr + f.tws);
                    mem.swap(ix.Ptr(D), p1, p2);
                },
            }
            mem.swap(ix.Ptr(D), p1, p2);
        }

        /// Factor `f`'s halfcomplex-to-real pass from `p1` to `p2`, which then swap.
        inline fn passBackward(self: *const Self, comptime D: type, f: Factor, l1: usize, p1: *ix.Ptr(D), p2: *ix.Ptr(D)) void {
            const P = backward.Backward(D);
            const ip = f.fct;
            const ido = self.length / (ip * l1);
            const tw = self.mem.ptr + f.tw;
            switch (ip) {
                4 => P.radb4(ido, l1, p1.*, p2.*, tw),
                2 => P.radb2(ido, l1, p1.*, p2.*, tw),
                3 => P.radb3(ido, l1, p1.*, p2.*, tw),
                5 => P.radb5(ido, l1, p1.*, p2.*, tw),
                else => general.radbg(D, ido, ip, l1, p1.*, p2.*, tw, self.mem.ptr + f.tws),
            }
            mem.swap(ix.Ptr(D), p1, p2);
        }

        /// A length of 1: only the scale.
        fn finishOne(comptime D: type, c: Slice(D), fct: T) void {
            c[0] *= ix.sp(D, fct);
        }

        /// `copy_and_norm`: the result to `c` if the passes left it in `p1`,
        /// times `fct`.
        fn finish(self: *const Self, comptime D: type, c: Slice(D), p1: ix.Ptr(D), fct: T) void {
            const len = self.length;
            const f = ix.sp(D, fct);
            if (p1 != c.ptr) {
                if (fct != 1) {
                    for (c, p1[0..len]) |*x, y| x.* = f * y;
                } else @memcpy(c, p1[0..len]);
            } else if (fct != 1) {
                for (c) |*x| x.* *= f;
            }
        }

        fn addFactor(self: *Self, f: usize) void {
            self.fact[self.nfact] = .{ .fct = f };
            self.nfact += 1;
        }

        fn factorize(self: *Self) void {
            var len = self.length;
            while (len % 4 == 0) {
                self.addFactor(4);
                len >>= 2;
            }
            if (len % 2 == 0) {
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
                if (f.fct > 5) size += 2 * f.fct;
                l1 *= f.fct;
            }
            return size;
        }

        fn compTwiddle(self: *Self, al: anytype, m: []T) Allocator.Error!void {
            var tw = try twiddle.Twiddles(T).init(al, self.length);
            defer tw.deinit(al);
            var l1: usize = 1;
            var ofs: usize = 0;
            for (self.fact[0..self.nfact], 0..) |*f, k| {
                const ip = f.fct;
                const ido = self.length / (l1 * ip);
                // the last factor doesn't need twiddles
                if (k < self.nfact - 1) {
                    f.tw = ofs;
                    ofs += (ip - 1) * (ido - 1);
                    for (1..ip) |j| for (1..(ido - 1) / 2 + 1) |i| {
                        const w = tw.at(j * l1 * i);
                        m[f.tw + (j - 1) * (ido - 1) + 2 * i - 2] = w.re;
                        m[f.tw + (j - 1) * (ido - 1) + 2 * i - 1] = w.im;
                    };
                }
                // special factors required by the general passes
                if (ip > 5) {
                    f.tws = ofs;
                    ofs += 2 * ip;
                    const s = m[f.tws..][0 .. 2 * ip];
                    s[0] = 1;
                    s[1] = 0;
                    var i: usize = 2;
                    var ic: usize = 2 * ip - 2;
                    while (i <= ic) : ({
                        i += 2;
                        ic -= 2;
                    }) {
                        const w = tw.at(i / 2 * (self.length / ip));
                        s[i] = w.re;
                        s[i + 1] = w.im;
                        s[ic] = w.re;
                        s[ic + 1] = -w.im;
                    }
                }
                l1 *= ip;
            }
        }
    };
}
