//! `deviationSums`: `Σ(x − m)` and `Σ|x − m|²` in one pass, for the
//! corrected two-pass variance (Chan, Golub and LeVeque, "Algorithms for
//! computing the sample variance", The American Statistician 37, 1983):
//! `(Σd² − |Σd|²/n) / (n − 1)`. `centralMoments`: `Σd` to `Σd⁴` likewise,
//! for skewness and kurtosis (#1145); `absDeviationSum`: `Σ|d|`, for the
//! mean absolute deviation (#1152). Chunked as the BLAS's sums, each
//! chunk's sums folded in chunk order, so the bits depend on neither the
//! worker count nor the order (#605). Every chunk sums about the same `m`,
//! so the sums fold by addition, with no pairwise update of the moments.

const std = @import("std");
const types = @import("../blas/types.zig");
const util = @import("../blas/util.zig");
const threading = @import("../blas/threading.zig");
const strided = @import("../blas/strided.zig");
const shared = @import("../blas/vector/util.zig");
const api = @import("../blas/blas1/api.zig");
const core = @import("../blas/blas1/interface.zig");
const fast = @import("../blas/blas1/fast.zig");
const compensated = @import("../blas/blas1/compensated.zig");
const binned = @import("../blas/blas1/binned.zig");

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const ConstStrided = strided.ConstStrided;
const Summation = api.Summation;
const Wide = compensated.Wide;

/// Whether NaNs count: MATLAB's "includenan", the default, or "omitnan"
/// (`rstd.math.stats`' options pass it through). A complex element is NaN
/// where either part is.
pub const Nan = enum { include, omit };

/// `Σ(x − m)` and `Σ|x − m|²` over `count` elements (fewer than `x`'s where
/// NaNs are omitted).
pub fn DeviationSums(comptime T: type) type {
    return struct { sum: T, sum_sq: Float(T), count: usize };
}

/// `Σd`, `Σd²`, `Σd³` and `Σd⁴` for `d = x − m` over `count` elements
/// (fewer than `x`'s where NaNs are omitted).
pub fn CentralMomentSums(comptime F: type) type {
    return struct { sum: F, m2: F, m3: F, m4: F, count: usize };
}

/// `Σ|x − m|` over `count` elements (fewer than `x`'s where NaNs are
/// omitted).
pub fn AbsDeviationSum(comptime T: type) type {
    return struct { sum: Float(T), count: usize };
}

/// `Σ(x − m)` and `Σ|x − m|²` over `x`, summed as `s` says: `.plain` in
/// `f64` for `f32` (`Float(T)` for wider types), `.compensated` with
/// Neumaier's compensation there, `.fast` in `f32` lanes for `f32` and
/// `Complex(f32)` (`fast.zig`'s), else as `.plain`, `.reproducible` binned
/// (`blas1/binned.zig`); NaNs omitted as `nan` says, `.fast` then summing as
/// `.plain`. Taken in memory order, whatever
/// the stride's sign.
pub fn deviationSums(io: Io, comptime T: type, s: Summation, nan: Nan, m: T, x: ConstStrided(T)) Io.Cancelable!DeviationSums(T) {
    const r = try sums(io, T, .deviation, s, nan, m, x);
    const sum: T = if (comptime isComplex(T)) .init(@floatCast(r.s[0]), @floatCast(r.s[1])) else @floatCast(r.s[0]);
    return .{ .sum = sum, .sum_sq = @floatCast(r.s[2]), .count = r.count };
}

/// `Σd`, `Σd²`, `Σd³` and `Σd⁴` for `d = x − m` over real `x`, summed and
/// with NaNs as `deviationSums`' (`.fast` in `f32` lanes for `f32`), each
/// power from `d` rounded to the accumulating type. With `m` the mean, the
/// central moments follow by the binomial correction `rstd.math.stats`'
/// `skewness` and `kurtosis` take.
pub fn centralMoments(io: Io, comptime T: type, s: Summation, nan: Nan, m: T, x: ConstStrided(T)) Io.Cancelable!CentralMomentSums(T) {
    if (comptime isComplex(T)) @compileError("rstd.math.kernels.stats.centralMoments: " ++ @typeName(T) ++ " is not real");
    const r = try sums(io, T, .powers, s, nan, m, x);
    return .{ .sum = @floatCast(r.s[0]), .m2 = @floatCast(r.s[1]), .m3 = @floatCast(r.s[2]), .m4 = @floatCast(r.s[3]), .count = r.count };
}

/// `Σ|x − m|` over `x`, `|d|` a complex element's magnitude
/// (`std.math.hypot`), summed and with NaNs as `deviationSums`' (`.fast` in
/// `f32` lanes for real `f32`, complex as `.plain`).
pub fn absDeviationSum(io: Io, comptime T: type, s: Summation, nan: Nan, m: T, x: ConstStrided(T)) Io.Cancelable!AbsDeviationSum(T) {
    const r = try sums(io, T, .absolute, s, nan, m, x);
    return .{ .sum = @floatCast(r.s[0]), .count = r.count };
}

/// The sums each element adds: `deviation`'s `Σd` (real and imaginary
/// parts) and `Σ|d|²`; `powers`' `Σd` to `Σd⁴`; `absolute`'s `Σ|d|`.
const Terms = enum {
    deviation,
    powers,
    absolute,

    fn count(t: Terms) usize {
        return switch (t) {
            .deviation => 3,
            .powers => 4,
            .absolute => 1,
        };
    }

    /// Whether `.fast` sums `T`'s terms in `f32` lanes.
    fn inLanes(t: Terms, comptime T: type) bool {
        return fast.serves(T) and !(t == .absolute and isComplex(T));
    }
};

fn sums(io: Io, comptime T: type, comptime terms: Terms, s: Summation, nan: Nan, m: T, x: ConstStrided(T)) Io.Cancelable!Result(T, terms.count()) {
    const n = x.n;
    const inc: isize = if (n <= 1) 1 else @intCast(@abs(x.stride));
    const p: [*]const T = x.data.ptr;
    const r = if (nan == .omit) switch (s) {
        .compensated => try reduce(io, T, n, PlainCtx(T, terms, .compensated, true){ .x = p, .inc = inc, .m = m }),
        .reproducible => try reduce(io, T, n, PlainCtx(T, terms, .binned, true){ .x = p, .inc = inc, .m = m }),
        .plain, .fast => try reduce(io, T, n, PlainCtx(T, terms, .plain, true){ .x = p, .inc = inc, .m = m }),
    } else switch (s) {
        .plain => try reduce(io, T, n, PlainCtx(T, terms, .plain, false){ .x = p, .inc = inc, .m = m }),
        .compensated => try reduce(io, T, n, PlainCtx(T, terms, .compensated, false){ .x = p, .inc = inc, .m = m }),
        .reproducible => try reduce(io, T, n, PlainCtx(T, terms, .binned, false){ .x = p, .inc = inc, .m = m }),
        .fast => if (comptime terms.inLanes(T))
            try reduce(io, T, n, FastCtx(T, terms){ .x = p, .inc = inc, .m = m })
        else
            try reduce(io, T, n, PlainCtx(T, terms, .plain, false){ .x = p, .inc = inc, .m = m }),
    };
    return .{ .s = r.s, .count = if (nan == .omit) r.count else n };
}

/// How a chunk's sums accumulate.
const AccKind = enum { plain, compensated, binned };

/// A chunk's `k` sums, accumulated as `acc` says in `Wide(T)`, and the
/// elements taken where NaNs are omitted.
fn Part(comptime T: type, comptime acc: AccKind, comptime len: usize) type {
    const W = Wide(T);
    return struct {
        s: [k]Acc = @splat(.{}),
        count: usize = 0,

        const Self = @This();
        const k = len;
        const Acc = switch (acc) {
            .plain => Plain,
            .compensated => compensated.Acc(W),
            .binned => binned.Binned(W),
        };

        const Plain = struct {
            s: W = 0,

            inline fn add(a: *Plain, v: W) void {
                a.s = util.rounded(W, a.s + v);
            }

            fn merge(a: Plain, b: Plain) Plain {
                return .{ .s = util.rounded(W, a.s + b.s) };
            }

            fn value(a: Plain) W {
                return a.s;
            }
        };

        fn merge(a: Self, b: Self) Self {
            var r: Self = .{ .count = a.count + b.count };
            inline for (0..k) |j| r.s[j] = a.s[j].merge(b.s[j]);
            return r;
        }
    };
}

/// The folded sums, in `Wide(T)`.
fn Result(comptime T: type, comptime k: usize) type {
    return struct { s: [k]Wide(T), count: usize };
}

/// `x` from element 0 at stride `inc`, and the shift `m`; `.plain`,
/// `.compensated` and binned element by element, skipping NaNs if `omit`.
/// `.plain` takes a chunk's `k`th element summed into lane `k mod 4`, the
/// lanes folded in order: four add chains, not one, as one chain waits on
/// each add's latency (#1217). `.compensated` ran slower in four lanes on
/// Haswell, and binned sums fold exactly in any order: both keep one lane.
fn PlainCtx(comptime T: type, comptime terms: Terms, comptime acc: AccKind, comptime omit: bool) type {
    return struct {
        x: [*]const T,
        inc: isize,
        m: T,

        pub const P = Part(T, acc, terms.count());
        const lanes = if (acc == .plain) 4 else 1;

        pub fn part(c: @This(), ch: threading.Chunk) P {
            var l: [lanes]P = @splat(.{});
            if (omit) {
                // lanes by the elements taken: the rest's sums, as without NaNs
                var t: usize = 0;
                for (ch.start..ch.end) |i| {
                    if (c.take(&l[t % lanes], i)) t += 1;
                }
            } else if (lanes == 1) {
                for (ch.start..ch.end) |i| _ = c.take(&l[0], i);
            } else {
                var i = ch.start;
                while (i + lanes <= ch.end) : (i += lanes) {
                    inline for (0..lanes) |j| _ = c.take(&l[j], i + j);
                }
                for (i..ch.end, 0..) |e, j| _ = c.take(&l[j], e);
            }
            var r = l[0];
            inline for (1..lanes) |j| r = P.merge(r, l[j]);
            return r;
        }

        /// Element `i`'s terms into `r`; false where it is a NaN omitted.
        inline fn take(c: @This(), r: *P, i: usize) bool {
            const W = Wide(T);
            const a = util.at(T, @constCast(c.x), @as(i64, @intCast(i)) * c.inc).*;
            if (omit) {
                if (isNan(T, a)) return false;
                r.count += 1;
            }
            switch (terms) {
                .deviation => if (comptime isComplex(T)) {
                    const dr = util.rounded(W, @as(W, a.re) - @as(W, c.m.re));
                    const di = util.rounded(W, @as(W, a.im) - @as(W, c.m.im));
                    r.s[0].add(dr);
                    r.s[1].add(di);
                    r.s[2].add(dr * dr);
                    r.s[2].add(di * di);
                } else {
                    const d = util.rounded(W, @as(W, a) - @as(W, c.m));
                    r.s[0].add(d);
                    r.s[2].add(d * d);
                },
                .powers => {
                    const d = util.rounded(W, @as(W, a) - @as(W, c.m));
                    const d2 = util.rounded(W, d * d);
                    r.s[0].add(d);
                    r.s[1].add(d2);
                    r.s[2].add(d2 * d);
                    r.s[3].add(d2 * d2);
                },
                .absolute => if (comptime isComplex(T)) {
                    const dr = util.rounded(W, @as(W, a.re) - @as(W, c.m.re));
                    const di = util.rounded(W, @as(W, a.im) - @as(W, c.m.im));
                    r.s[0].add(std.math.hypot(dr, di));
                } else {
                    r.s[0].add(@abs(@as(W, a) - @as(W, c.m)));
                },
            }
            return true;
        }
    };
}

/// The deviations' terms for `fast.laneSums`: `d = x − m`, then `d` and
/// `d²` (fused where an instruction does it), `m`'s parts alternating over
/// a complex element's floats.
fn Deviations(comptime complex: bool) type {
    return struct {
        re: f32,
        im: f32,

        pub const k = 2;

        inline fn shift(d: @This(), comptime Vt: type) Vt {
            if (!complex) return @splat(d.re);
            const len = @typeInfo(Vt).vector.len;
            const even = std.simd.iota(u32, len) % @as(@Vector(len, u32), @splat(2)) == @as(@Vector(len, u32), @splat(0));
            return @select(f32, even, @as(Vt, @splat(d.re)), @as(Vt, @splat(d.im)));
        }

        pub inline fn add(d: @This(), comptime Vt: type, acc: *[k]Vt, v: Vt) void {
            const e = v - d.shift(Vt);
            acc[0] += e;
            acc[1] = shared.mulAdd(Vt, e, e, acc[1]);
        }

        pub inline fn addOne(d: @This(), s: anytype, lane: usize, v: f32) void {
            const e = v - (if (lane == 0) d.re else d.im);
            s[0][lane] += e;
            s[1][lane] = shared.mulAdd(f32, e, e, s[1][lane]);
        }
    };
}

/// `centralMoments`' terms for `fast.laneSums`: `d = x − m`, then `d` to
/// `d⁴`, `d²` rounded once and each product fused where an instruction
/// does it.
const Powers = struct {
    m: f32,

    pub const k = 4;

    pub inline fn add(p: Powers, comptime Vt: type, acc: *[k]Vt, v: Vt) void {
        const e = v - @as(Vt, @splat(p.m));
        const e2 = e * e;
        acc[0] += e;
        acc[1] += e2;
        acc[2] = shared.mulAdd(Vt, e2, e, acc[2]);
        acc[3] = shared.mulAdd(Vt, e2, e2, acc[3]);
    }

    pub inline fn addOne(p: Powers, s: anytype, lane: usize, v: f32) void {
        const e = v - p.m;
        const e2 = e * e;
        s[0][lane] += e;
        s[1][lane] += e2;
        s[2][lane] = shared.mulAdd(f32, e2, e, s[2][lane]);
        s[3][lane] = shared.mulAdd(f32, e2, e2, s[3][lane]);
    }
};

/// `absDeviationSum`'s terms for `fast.laneSums`: `|x − m|`.
const Absolute = struct {
    m: f32,

    pub const k = 1;

    pub inline fn add(p: Absolute, comptime Vt: type, acc: *[k]Vt, v: Vt) void {
        acc[0] += @abs(v - @as(Vt, @splat(p.m)));
    }

    pub inline fn addOne(p: Absolute, s: anytype, lane: usize, v: f32) void {
        s[0][lane] += @abs(v - p.m);
    }
};

/// `x` and `m` for `.fast`, in `f32` lanes; each chunk's sums widened to
/// `f64` for the fold.
fn FastCtx(comptime T: type, comptime terms: Terms) type {
    return struct {
        x: [*]const T,
        inc: isize,
        m: T,

        const complex = isComplex(T);
        const w = if (complex) 2 else 1;
        pub const P = Part(T, .plain, terms.count());

        pub fn part(c: @This(), ch: threading.Chunk) P {
            const n = ch.end - ch.start;
            const x: [*]const f32 = @ptrCast(util.at(T, @constCast(c.x), @as(i64, @intCast(ch.start)) * c.inc));
            var r: P = .{};
            switch (terms) {
                .deviation => {
                    const map: Deviations(complex) = if (complex) .{ .re = c.m.re, .im = c.m.im } else .{ .re = c.m, .im = 0 };
                    const s = if (c.inc == 1) fast.laneSums(w, map, w * n, x) else fast.stridedSums(w, w, map, n, x, c.inc);
                    r.s[0].s = s[0][0];
                    if (complex) r.s[1].s = s[0][1];
                    r.s[2].s = if (complex) @as(f64, s[1][0]) + @as(f64, s[1][1]) else s[1][0];
                },
                inline .powers, .absolute => |t| {
                    const map = if (t == .powers) Powers{ .m = c.m } else Absolute{ .m = c.m };
                    const s = if (c.inc == 1) fast.laneSums(1, map, n, x) else fast.stridedSums(1, 1, map, n, x, c.inc);
                    inline for (0..@TypeOf(map).k) |j| r.s[j].s = s[j][0];
                },
            }
            return r;
        }
    };
}

fn reduce(io: Io, comptime T: type, n: usize, ctx: anytype) Io.Cancelable!Result(T, @TypeOf(ctx).P.k) {
    const C = @TypeOf(ctx);
    const P = C.P;
    // f32 and f64 thread, as the BLAS's sums; wider types run in one chunk
    const F = Float(T);
    const one = (F != f32 and F != f64) or types.isExtended(F) or threading.serial(.dot, T, n);
    const r: P = if (n == 0) .{} else if (one) C.part(ctx, .{ .index = 0, .start = 0, .end = n }) else blk: {
        const p = threading.plan(.dot, T, n, n, .even, core.quantum);
        break :blk try threading.reduce(io, &p, P, ctx, C.part, P.merge);
    };
    var out: Result(T, P.k) = .{ .s = undefined, .count = r.count };
    inline for (0..P.k) |j| out.s[j] = r.s[j].value();
    return out;
}

fn isNan(comptime T: type, a: T) bool {
    return if (comptime isComplex(T)) std.math.isNan(a.re) or std.math.isNan(a.im) else std.math.isNan(a);
}
