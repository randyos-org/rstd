//! `Plan`'s four-step split for a large `n = n1 n2` (Bailey's, "FFTs in
//! external or hierarchical memory", J. Supercomputing 4, 1990): `n2`
//! column transforms of `n1`, each output times `exp(∓2πi j2 k1 / n)`, then
//! `n1` row transforms of `n2` into the transposed result. Each step's
//! transforms are a batch through `io` (`batch.zig`), SIMD lanes where the
//! sub-plan has them, so one transform takes the threads. The factors follow
//! `n` alone, so the bits depend on neither the worker count nor the order.

const std = @import("std");
const cmplx = @import("cmplx.zig");
const twiddle = @import("twiddle.zig");
const batch = @import("batch.zig");
const util = @import("util.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const C = cmplx.C;

/// The smallest `n` split (#156).
pub const min_n = 1 << 15;

/// The smallest factor split off: shorter columns or rows waste the passes.
const min_factor = 32;

/// `n1`, the largest divisor of `n` at most `√n`, if `n` is split: at
/// least `min_n`, a prime factor past 11, and `n1` at least `min_factor`.
/// Such an `n` takes Bluestein's or the generic pass in the plain plans,
/// which the split beat on one thread (1.0 to 5 times on the Intel Mac,
/// #156); on 2, 3 and 5 alone pffft's ran 2 to 5 times the split's.
pub fn factor(n: usize) ?usize {
    if (n < min_n or util.largestPrimeFactor(n) <= 11) return null;
    var d = std.math.sqrt(n);
    while (d >= min_factor) : (d -= 1) {
        if (n % d == 0) return d;
    }
    return null;
}

/// `Sub` is `Plan(T)`, the columns' and rows' plans.
pub fn Split(comptime T: type, comptime Sub: type) type {
    return struct {
        n1: usize,
        n2: usize,
        cols: Sub,
        rows: Sub,
        /// `exp(2πi j2 k1 / n)` at `k1 n2 + j2`.
        tw: []C(T),
        /// Scratch per sub-transform slot.
        sub_len: usize,

        const Self = @This();

        pub fn init(allocator: Allocator, n: usize, n1: usize) Allocator.Error!Self {
            const n2 = n / n1;
            var cols = try initSub(allocator, n1);
            errdefer cols.deinit(allocator);
            var rows = try initSub(allocator, n2);
            errdefer rows.deinit(allocator);
            const tw = try allocator.alloc(C(T), n);
            errdefer allocator.free(tw);
            var t = try twiddle.Twiddles(T).init(allocator, n);
            defer t.deinit(allocator);
            for (0..n1) |k1| for (0..n2) |j2| {
                tw[k1 * n2 + j2] = t.at(j2 * k1);
            };
            return .{ .n1 = n1, .n2 = n2, .cols = cols, .rows = rows, .tw = tw, .sub_len = @max(cols.scratchLen(), rows.scratchLen()) };
        }

        fn initSub(allocator: Allocator, m: usize) Allocator.Error!Sub {
            return Sub.initOwn(allocator, m) catch |e| switch (e) {
                error.OutOfMemory => |x| x,
                // `m` is positive, and `initOwn` has no stub path
                error.ZeroLength, error.NotImplemented => unreachable,
            };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.cols.deinit(allocator);
            self.rows.deinit(allocator);
            allocator.free(self.tw);
            self.* = undefined;
        }

        /// `work`'s length: the transposed values and a slot group of each
        /// sub-plan's lanes.
        pub fn workLen(self: Self) usize {
            const lanes = @max(self.cols.lanes(), self.rows.lanes());
            return self.n1 * self.n2 + @max(self.n1 * self.n2, lanes * self.sub_len);
        }

        /// `c := f * FFT(c)`, `work` at least `workLen()`; without `io`, on
        /// this thread.
        pub fn exec(self: *const Self, io: ?Io, c: []C(T), work: []C(T), f: T, fwd: bool) Io.Cancelable!void {
            const n = self.n1 * self.n2;
            const w = work[0..n];
            const sub = work[n..];
            const cols: Cols = .{ .s = self, .c = c, .w = w, .sub = sub, .fwd = fwd };
            try steps(io, self.n2, sub.len / self.sub_len, self.cols.lanes(), &cols, Cols.group, Cols.one);
            const rows: Rows = .{ .s = self, .c = c, .w = w, .sub = sub, .fwd = fwd, .f = f };
            try steps(io, self.n1, sub.len / self.sub_len, self.rows.lanes(), &rows, Rows.group, Rows.one);
        }

        /// A step's transforms through `io`, or in order on this thread.
        fn steps(io: ?Io, count: usize, slots: usize, lanes: usize, ctx: anytype, comptime group: fn (@TypeOf(ctx), usize, usize) void, comptime one: fn (@TypeOf(ctx), usize, usize) void) Io.Cancelable!void {
            if (comptime Sub.vlen == 1) {
                if (io) |i| return batch.run(i, count, slots, ctx, one);
                for (0..count) |k| one(ctx, k, 0);
            } else {
                if (io) |i| return batch.runLanes(i, count, slots, lanes, ctx, group, one);
                var k: usize = 0;
                if (lanes > 1) while (k + lanes <= count) : (k += lanes) group(ctx, k, 0);
                while (k < count) : (k += 1) one(ctx, k, 0);
            }
        }

        /// `c[j1 n2 + j2]` over `j1`, transformed, twiddled into `w[k1 n2 + j2]`.
        const Cols = struct {
            s: *const Self,
            c: []const C(T),
            w: []C(T),
            sub: []C(T),
            fwd: bool,

            fn one(x: *const Cols, j2: usize, slot: usize) void {
                const s = x.s;
                const sl = s.sub_len;
                const buf = x.sub[slot * sl ..][0..s.n1];
                for (buf, 0..) |*b, j1| b.* = x.c[j1 * s.n2 + j2];
                s.cols.exec(buf, x.sub[slot * sl + s.n1 ..][0 .. sl - s.n1], 1, x.fwd);
                for (buf, 0..) |b, k1| x.w[k1 * s.n2 + j2] = turn(s, x.fwd, b, k1 * s.n2 + j2);
            }

            fn group(x: *const Cols, k0: usize, slot: usize) void {
                const sl = x.s.sub_len * Sub.vlen;
                x.s.cols.execGroup(null, x.sub[slot * sl ..][0..sl], Lines{ .x = x, .k0 = k0 }, 1, x.fwd);
            }

            const Lines = struct {
                x: *const Cols,
                k0: usize,

                pub inline fn load(l: Lines, lane: usize, i: usize) C(T) {
                    return l.x.c[i * l.x.s.n2 + l.k0 + lane];
                }
                pub inline fn store(l: Lines, lane: usize, i: usize, v: C(T)) void {
                    const j2 = l.k0 + lane;
                    l.x.w[i * l.x.s.n2 + j2] = turn(l.x.s, l.x.fwd, v, i * l.x.s.n2 + j2);
                }
            };
        };

        /// `w[k1 n2 + j2]` over `j2`, transformed into `c[k1 + n1 k2]`.
        const Rows = struct {
            s: *const Self,
            c: []C(T),
            w: []const C(T),
            sub: []C(T),
            fwd: bool,
            f: T,

            fn one(x: *const Rows, k1: usize, slot: usize) void {
                const s = x.s;
                const sl = s.sub_len;
                const buf = x.sub[slot * sl ..][0..s.n2];
                @memcpy(buf, x.w[k1 * s.n2 ..][0..s.n2]);
                s.rows.exec(buf, x.sub[slot * sl + s.n2 ..][0 .. sl - s.n2], x.f, x.fwd);
                for (buf, 0..) |b, k2| x.c[k1 + s.n1 * k2] = b;
            }

            fn group(x: *const Rows, k0: usize, slot: usize) void {
                const sl = x.s.sub_len * Sub.vlen;
                x.s.rows.execGroup(null, x.sub[slot * sl ..][0..sl], Lines{ .x = x, .k0 = k0 }, x.f, x.fwd);
            }

            const Lines = struct {
                x: *const Rows,
                k0: usize,

                pub inline fn load(l: Lines, lane: usize, i: usize) C(T) {
                    return l.x.w[(l.k0 + lane) * l.x.s.n2 + i];
                }
                pub inline fn store(l: Lines, lane: usize, i: usize, v: C(T)) void {
                    l.x.c[l.k0 + lane + l.x.s.n1 * i] = v;
                }
            };
        };

        /// `v exp(∓2πi j2 k1 / n)`, `k = k1 n2 + j2`.
        inline fn turn(s: *const Self, fwd: bool, v: C(T), k: usize) C(T) {
            const t = s.tw[k];
            return if (fwd) cmplx.twiddle(T, true, v, t) else cmplx.twiddle(T, false, v, t);
        }
    };
}
