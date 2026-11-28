//! `RealPlan`'s even `n` on a complex `Plan` of `m = n / 2` (#911): the
//! reals as `z_k = x_2k + i x_2k+1`, `Z = DFT_m(z)`, then `X_k = E_k - i w_k
//! O_k`, `E_k = (Z_k + conj Z_(m-k)) / 2`, `O_k = (Z_k - conj Z_(m-k)) / 2`,
//! `w_k = exp(-2πi k / n)`, and back (Numerical Recipes' `realft`). Taken
//! where `m` takes `Plan`'s four-step split (`split.zig`), so the real
//! transform shares its threads and its bits follow `n` alone.

const std = @import("std");
const cmplx = @import("cmplx.zig");
const twiddle = @import("twiddle.zig");
const split = @import("split.zig");
const complex_plan = @import("plan.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const C = cmplx.C;

/// Whether `RealPlan` at `n` takes `Half`: `n` even and `n / 2` split.
pub fn takes(n: usize) bool {
    return n % 2 == 0 and split.factor(n / 2) != null;
}

pub fn Half(comptime T: type) type {
    return struct {
        n: usize,
        plan: complex_plan.Plan(T),
        /// `exp(2πi k / n)`, `k < n / 2`.
        tw: []C(T),

        const Self = @This();

        /// `takes(n)`.
        pub fn init(allocator: Allocator, n: usize) Allocator.Error!Self {
            const m = n / 2;
            var plan = complex_plan.Plan(T).initSplit(allocator, m, split.factor(m).?) catch |e| return switch (e) {
                error.OutOfMemory => |x| x,
                // `m` is positive, and the split has no stub path
                error.ZeroLength, error.NotImplemented => unreachable,
            };
            errdefer plan.deinit(allocator);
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

        /// `rest`'s length in reals: the result, then the complex plan's.
        pub fn restLen(self: Self) usize {
            return self.n + 2 * (self.plan.scratchLen() - self.n / 2);
        }

        /// `buf` (`n` reals, the halfcomplex order on the spectrum side) times
        /// `f`, `rest` at least `restLen()`; without `io`, on this thread.
        pub fn exec(self: *const Self, io: ?Io, buf: []T, rest: []T, f: T, fwd: bool) Io.Cancelable!void {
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

        fn complex(self: *const Self, io: ?Io, z: []C(T), work: []C(T), f: T, fwd: bool) Io.Cancelable!void {
            if (io) |i| return self.plan.execThrough(i, z, work, f, fwd);
            self.plan.exec(z, work, f, fwd);
        }

        /// `X_k`, `0 < k < m`, from the halfcomplex order.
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
