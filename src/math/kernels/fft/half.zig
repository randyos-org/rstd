//! `RealPlan` on `Plan`'s four-step split (`split.zig`). An even `n` on the
//! complex plan of `m = n / 2` (#911): the reals as `z_k = x_2k + i
//! x_2k+1`, `Z = DFT_m(z)`, then `X_k = E_k - i w_k O_k`, `E_k = (Z_k +
//! conj Z_(m-k)) / 2`, `O_k = (Z_k - conj Z_(m-k)) / 2`, `w_k = exp(-2πi k
//! / n)`, and back (Numerical Recipes' `realft`). An odd `n` on the plan of
//! `n` itself (#922): the reals with zero imaginary parts, twice the work,
//! and back from the half spectrum and its conjugates. Taken where the
//! split takes `m`, or `n` with a prime factor from `odd_min_prime`, so the
//! real transform shares its threads and its bits follow `n` alone.

const std = @import("std");
const cmplx = @import("cmplx.zig");
const twiddle = @import("twiddle.zig");
const split = @import("split.zig");
const complex_plan = @import("plan.zig");
const util = @import("util.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const C = cmplx.C;

/// The smallest largest prime factor of an odd `n` taken. On one thread on
/// the Intel Mac the split ran 1.0 to 7 times the plain plans from 127 up
/// (Bluestein's or the generic pass), 0.63 to 1.1 times from 13 to 61
/// (the mixed radix), #922.
const odd_min_prime = 127;

/// Whether `RealPlan` at `n` takes `Half`: `n / 2` split for an even `n`;
/// `n` split for an odd one, its largest prime factor `odd_min_prime` or more.
pub fn takes(n: usize) bool {
    if (split.factor(complexLen(n)) == null) return false;
    return n % 2 == 0 or util.largestPrimeFactor(n) >= odd_min_prime;
}

/// The complex plan's length: `n / 2` for an even `n`, else `n`.
fn complexLen(n: usize) usize {
    return if (n % 2 == 0) n / 2 else n;
}

pub fn Half(comptime T: type) type {
    return struct {
        n: usize,
        plan: complex_plan.Plan(T),
        /// `exp(2πi k / n)`, `k < n / 2`, for an even `n`; else empty.
        tw: []C(T),

        const Self = @This();

        /// `takes(n)`.
        pub fn init(allocator: Allocator, n: usize) Allocator.Error!Self {
            const m = complexLen(n);
            var plan = complex_plan.Plan(T).initSplit(allocator, m, split.factor(m).?) catch |e| return switch (e) {
                error.OutOfMemory => |x| x,
                // `m` is positive, and the split has no stub path
                error.ZeroLength, error.NotImplemented => unreachable,
            };
            errdefer plan.deinit(allocator);
            if (n % 2 == 1) return .{ .n = n, .plan = plan, .tw = &.{} };
            const tw = try allocator.alloc(C(T), m);
            errdefer allocator.free(tw);
            var t = try twiddle.Twiddles(T).init(allocator, n);
            defer t.deinit(allocator);
            for (tw, 0..) |*w, k| w.* = t.at(k);
            return .{ .n = n, .plan = plan, .tw = tw };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.plan.deinit(allocator);
            allocator.free(self.tw);
            self.* = undefined;
        }

        /// `rest`'s length in reals: the result (even `n`) or the complex
        /// values (odd), `2 m`, then the complex plan's, `2 (scratchLen() - m)`.
        pub fn restLen(self: Self) usize {
            return 2 * self.plan.scratchLen();
        }

        /// `buf` (`n` reals, the halfcomplex order on the spectrum side) times
        /// `f`, `rest` at least `restLen()`; without `io`, on this thread.
        pub fn exec(self: *const Self, io: ?Io, buf: []T, rest: []T, f: T, fwd: bool) Io.Cancelable!void {
            if (self.n % 2 == 1) return self.execOdd(io, buf, rest, f, fwd);
            const m = self.n / 2;
            const z = complexes(buf);
            const tmp = rest[0..self.n];
            const work = complexes(rest[self.n..]);
            if (fwd) {
                try self.complex(io, z, work, f, true);
                // `X_0` and `X_m` from `Z_0`, the rest in pairs from `Z_k`, `Z_(m-k)`
                tmp[0] = z[0].re + z[0].im;
                tmp[self.n - 1] = z[0].re - z[0].im;
                for (1..m) |k| {
                    const a = z[k];
                    const b: C(T) = .{ .re = z[m - k].re, .im = -z[m - k].im };
                    const e = cmplx.scale(T, cmplx.add(T, a, b), 0.5);
                    const o = cmplx.scale(T, cmplx.sub(T, a, b), 0.5);
                    // `-i w_k o`, `w_k = conj(tw_k)`
                    const wo = cmplx.twiddle(T, true, o, self.tw[k]);
                    tmp[2 * k - 1] = e.re + wo.im;
                    tmp[2 * k] = e.im - wo.re;
                }
                @memcpy(buf, tmp);
            } else {
                // `Z_k = (X_k + conj X_(m-k)) + i (X_k - conj X_(m-k)) tw_k`, twice `Z_k`
                @memcpy(tmp, buf);
                const x0 = tmp[0];
                const xm = tmp[self.n - 1];
                z[0] = .{ .re = x0 + xm, .im = x0 - xm };
                for (1..m) |k| {
                    const a = at(tmp, k);
                    const c = at(tmp, m - k);
                    const b: C(T) = .{ .re = c.re, .im = -c.im };
                    const e = cmplx.add(T, a, b);
                    const o = cmplx.twiddle(T, false, cmplx.sub(T, a, b), self.tw[k]);
                    z[k] = .{ .re = e.re - o.im, .im = e.im + o.re };
                }
                try self.complex(io, z, work, f, false);
            }
        }

        /// `exec` for an odd `n`: the reals as complex values in `rest`.
        fn execOdd(self: *const Self, io: ?Io, buf: []T, rest: []T, f: T, fwd: bool) Io.Cancelable!void {
            const n = self.n;
            const z = complexes(rest[0 .. 2 * n]);
            const work = complexes(rest[2 * n ..]);
            if (fwd) {
                for (z, buf) |*c, x| c.* = .{ .re = x, .im = 0 };
                try self.complex(io, z, work, f, true);
                buf[0] = z[0].re;
                for (1..n / 2 + 1) |k| {
                    buf[2 * k - 1] = z[k].re;
                    buf[2 * k] = z[k].im;
                }
            } else {
                z[0] = .{ .re = buf[0], .im = 0 };
                for (1..n / 2 + 1) |k| {
                    z[k] = at(buf, k);
                    z[n - k] = .{ .re = buf[2 * k - 1], .im = -buf[2 * k] };
                }
                try self.complex(io, z, work, f, false);
                for (buf, z) |*x, c| x.* = c.re;
            }
        }

        fn complex(self: *const Self, io: ?Io, z: []C(T), work: []C(T), f: T, fwd: bool) Io.Cancelable!void {
            if (io) |i| return self.plan.execThrough(i, z, work, f, fwd);
            self.plan.exec(z, work, f, fwd);
        }

        /// `X_k`, `0 < k`, `2 k < n`, from the halfcomplex order.
        inline fn at(h: []const T, k: usize) C(T) {
            return .{ .re = h[2 * k - 1], .im = h[2 * k] };
        }

        /// Reals as complex values, two to one.
        fn complexes(r: []T) []C(T) {
            const p: [*]C(T) = @ptrCast(r.ptr);
            return p[0 .. r.len / 2];
        }
    };
}
