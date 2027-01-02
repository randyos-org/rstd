//! Reproducible summation (#574): Demmel and Nguyen's binned accumulators
//! ("Parallel Reproducible Summation", IEEE Trans. Computers 64(7), 2015;
//! Ahrens, Demmel and Nguyen, "Algorithms for Efficient Reproducible
//! Floating Point Summation", ACM TOMS 46(3), 2020), written from the papers.
//! The sum depends only on the values, not their order or grouping, so its
//! bits are the same on any worker count, vector width or machine.
//!
//! The exponent range splits into bins of `W` bits at fixed boundaries. An
//! accumulator keeps `K` adjacent bins, starting at the coarsest the values
//! so far need; each bin's float holds an exact multiple of its granularity.
//! The bins start on fixed boundaries, so the sum is exact to at least
//! `(K - 1) W` bits (80) below the largest magnitude added, and to the finest
//! bin's granularity (`2^-1069` for `f64`): smaller subnormals drop.

const std = @import("std");
const rstd = @import("rstd");
const util = @import("../util.zig");
const compensated = @import("compensated.zig");
const types = rstd.math.kernels.blas.types;
const reduced = @import("reduced.zig");
const scalar = @import("../../../scalar.zig");

const Io = std.Io;
const Float = types.Float;

/// Bins an accumulator keeps.
const K = 3;

/// A binned accumulator over the float `F`: `add` each value, `merge`
/// accumulators in any order, then `value`.
pub fn Binned(comptime F: type) type {
    return struct {
        /// The coarsest bin kept; `empty` before any finite nonzero value.
        index: u32 = empty,
        /// Each bin's extractor plus its sum, `M + d` with `d` a multiple of
        /// the bin's granularity.
        p: [K]F = undefined,
        /// Each bin's whole quarters of `M` moved out of `p` by `renorm`.
        c: [K]i64 = @splat(0),
        /// Deposits since the last `renorm`.
        deposits: u32 = 0,
        /// The sum of the infinities and NaNs added, 0 if none.
        special: F = 0,

        const Self = @This();
        const empty = std.math.maxInt(u32);

        const prec = std.math.floatFractionalBits(F) + 1;
        /// Bits a bin covers.
        const W = if (prec >= 53) 40 else 13;
        /// The top exponent of bin 0: its extractor `1.5 * 2^(top + prec - W - 1)`
        /// is the largest that is finite.
        const top: i32 = std.math.floatExponentMax(F) - prec + W + 1;
        /// The smallest granularity, the least subnormal's.
        const bottom: i32 = std.math.floatExponentMin(F) - std.math.floatFractionalBits(F);
        /// Bins whose granularity is representable.
        const bins: u32 = @intCast(@divFloor(top - W - bottom, W) + 1);
        /// Deposits a bin takes before its sum could leave its binade.
        const endurance = 1 << (prec - W - 3);

        /// Bin `j`'s top exponent: it holds magnitudes below `2^e(j)`.
        fn e(j: u32) i32 {
            return top - @as(i32, @intCast(j)) * W;
        }

        fn extractor(j: u32) F {
            return std.math.ldexp(@as(F, 1.5), e(j) + prec - W - 1);
        }

        /// A quarter of bin `j`'s extractor's binade, `renorm`'s unit.
        fn quarter(j: u32) F {
            return std.math.ldexp(@as(F, 1), e(j) + prec - W - 3);
        }

        /// The finest bin whose coarser neighbor would extract nothing from
        /// `x`: `|x| < 2^(e(j) - 1)`; null if `x` is too large for bin 0.
        fn binOf(x: F) ?u32 {
            const ex = std.math.frexp(x).exponent - 1;
            const room = top - ex - 2;
            if (room < 0) return null;
            return @min(@as(u32, @intCast(@divFloor(room, W))), bins - 1);
        }

        /// `x` with its lowest significand bit set, so no extraction ties.
        fn orLow(x: F) F {
            const I = @Int(.unsigned, @bitSizeOf(F));
            return @bitCast(@as(I, @bitCast(x)) | 1);
        }

        pub fn add(a: *Self, x_wide: F) void {
            const x = util.rounded(F, x_wide);
            if (!std.math.isFinite(x)) {
                a.special = util.rounded(F, a.special + x);
                return;
            }
            if (x == 0) return;
            const j = binOf(x) orelse {
                // past bin 0's reach: equal exact parts small enough for it
                const s = std.math.frexp(x).exponent + 1 - top;
                const part = std.math.ldexp(x, -s);
                for (0..@as(usize, 1) << @intCast(s)) |_| a.add(part);
                return;
            };
            if (a.index == empty) a.start(j) else if (j < a.index) a.shift(j);
            if (a.deposits == endurance) a.renorm();
            var r = x;
            for (0..K) |k| {
                const b = a.index + @as(u32, @intCast(k));
                if (b >= bins) break;
                const q = util.rounded(F, a.p[k] + orLow(r));
                const d = util.rounded(F, q - a.p[k]);
                a.p[k] = q;
                r = util.rounded(F, r - d);
            }
            a.deposits += 1;
        }

        fn start(a: *Self, j: u32) void {
            a.index = j;
            for (0..K) |k| {
                const b = j + @as(u32, @intCast(k));
                a.p[k] = if (b < bins) extractor(b) else 0;
                a.c[k] = 0;
            }
            a.deposits = 0;
        }

        /// The window moved up to start at the coarser bin `j`; bins past
        /// its end are dropped, below the values' precision now.
        fn shift(a: *Self, j: u32) void {
            a.renorm();
            const old = a.*;
            a.start(j);
            for (0..K) |k| {
                const b = j + @as(u32, @intCast(k));
                if (b < old.index) continue;
                const from = b - old.index;
                if (from >= K) break;
                a.p[k] = old.p[from];
                a.c[k] = old.c[from];
            }
        }

        /// Each bin's sum brought to `[0, quarter)` above its extractor, the
        /// whole quarters into `c`: one representation for each value.
        fn renorm(a: *Self) void {
            if (a.index == empty) return;
            for (0..K) |k| {
                const b = a.index + @as(u32, @intCast(k));
                if (b >= bins) break;
                const m = extractor(b);
                const qtr = quarter(b);
                // `scalar.floor`: `@floor` keeps fractions on x87 (issue #264)
                const t = scalar.floor(util.rounded(F, a.p[k] - m) / qtr);
                a.p[k] = util.rounded(F, a.p[k] - t * qtr);
                a.c[k] += @intFromFloat(t);
            }
            a.deposits = 0;
        }

        pub fn merge(a: Self, b: Self) Self {
            var x = a;
            var y = b;
            x.special = util.rounded(F, a.special + b.special);
            if (y.index == empty) return x;
            if (x.index == empty) {
                y.special = x.special;
                return y;
            }
            x.renorm();
            y.renorm();
            if (y.index < x.index) x.shift(y.index) else if (x.index < y.index) y.shift(x.index);
            for (0..K) |k| {
                const bn = x.index + @as(u32, @intCast(k));
                if (bn >= bins) break;
                // both above their extractors by less than a quarter: exact
                x.p[k] = util.rounded(F, x.p[k] + util.rounded(F, y.p[k] - extractor(bn)));
                x.c[k] += y.c[k];
            }
            x.renorm();
            return x;
        }

        pub fn value(a: Self) F {
            if (a.special != 0) return a.special;
            if (a.index == empty) return 0;
            var x = a;
            x.renorm();
            var acc: compensated.Acc(F) = .{};
            for (0..K) |k| {
                const b = x.index + @as(u32, @intCast(k));
                if (b >= bins) break;
                acc.add(@as(F, @floatFromInt(x.c[k])) * quarter(b));
                acc.add(util.rounded(F, x.p[k] - extractor(b)));
            }
            return acc.value();
        }
    };
}

/// `sum`, reproducible: the sum of `x`, of `re + im` for complex.
pub fn sum(io: Io, comptime T: type, n: usize, x: [*]const T, incx: isize) Io.Cancelable!Float(T) {
    return reduced.sum(io, Binned, T, n, x, incx);
}

/// `asum`, reproducible: the sum of `|x|`, of `|re| + |im|` for complex.
pub fn asum(io: Io, comptime T: type, n: usize, x: [*]const T, incx: isize) Io.Cancelable!Float(T) {
    return reduced.asum(io, Binned, T, n, x, incx);
}

/// `dot` (`conj` for `dotc`), reproducible, each product rounded once.
pub fn dot(io: Io, comptime T: type, comptime conj: bool, n: usize, x: [*]const T, incx: isize, y: [*]const T, incy: isize) Io.Cancelable!T {
    return reduced.dot(io, Binned, T, conj, n, x, incx, y, incy);
}

test {
    _ = @import("../_test/blas1/binned.zig");
}
