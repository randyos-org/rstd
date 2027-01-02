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
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const threading = @import("../blas/threading/__root__.zig");
const strided = rstd.math.kernels.blas.strided;
const shared = @import("../blas/vector/util.zig");
const api = @import("../blas/blas1/api.zig");
const core = @import("../blas/blas1/interface/__root__.zig");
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
/// `.plain` over `f32` and `f64` where the target has `f64` vectors runs in
/// two `@Vector`s of `f64` lanes per sum (#1217, #1219; four on aarch64,
/// #1283): the elements taken (NaNs skipped) fill the lanes in order, the
/// vectors fold in a fixed order at the chunk's end, and the elements past
/// the last whole block go one by one, so the sums are those of the
/// elements taken alone, at any worker count. Complex `absolute` (a `hypot`
/// each) and the other modes go element by element.
fn PlainCtx(comptime T: type, comptime terms: Terms, comptime acc: AccKind, comptime omit: bool) type {
    return struct {
        x: [*]const T,
        inc: isize,
        m: T,

        pub const P = Part(T, acc, terms.count());
        const Self = @This();
        const F = Float(T);
        const complex = isComplex(T);
        const vectored = acc == .plain and (F == f32 or F == f64) and !(terms == .absolute and complex) and shared.lanes(f64) >= 2;
        /// Floats per element.
        const w = if (complex) 2 else 1;
        const L = shared.lanes(f64);
        const V = @Vector(L, f64);
        /// Vectors per sum: four on aarch64, where two leave its four vector
        /// pipes waiting on the adds' latency (#1283).
        const vectors = if (sysinfo.target.cpu.arch.isAarch64()) 4 else 2;
        /// Floats per block: `vectors` vectors, whole elements as `L` is even.
        const block = vectors * L;
        const Lanes = [vectors][terms.count()]V;

        pub fn part(c: Self, ch: threading.Chunk) P {
            var r: P = .{};
            if (comptime !vectored) {
                for (ch.start..ch.end) |i| c.addAt(&r, i);
                return r;
            }
            var lanes: Lanes = @splat(@splat(@splat(0)));
            if (!omit and c.inc == 1) {
                const x: [*]const F = @ptrCast(c.x + ch.start);
                const len = w * (ch.end - ch.start);
                var i: usize = 0;
                while (i + block <= len) : (i += block) c.addBlock(&lanes, x[i..][0..block]);
                c.fold(&r, lanes);
                for (ch.start + i / w..ch.end) |e| c.addAt(&r, e);
                return r;
            }
            // strided, or NaNs skipped: the elements taken staged in order
            var stage: [block]F = undefined;
            var s: usize = 0;
            for (ch.start..ch.end) |e| {
                const a = c.load(e);
                if (omit) {
                    if (isNan(T, a)) continue;
                    r.count += 1;
                }
                if (comptime complex) {
                    stage[s] = a.re;
                    stage[s + 1] = a.im;
                } else stage[s] = a;
                s += w;
                if (s == block) {
                    c.addBlock(&lanes, &stage);
                    s = 0;
                }
            }
            c.fold(&r, lanes);
            var j: usize = 0;
            while (j < s) : (j += w) c.add(&r, if (comptime complex) .init(stage[j], stage[j + 1]) else stage[j]);
            return r;
        }

        fn load(c: Self, i: usize) T {
            return util.at(T, @constCast(c.x), @as(i64, @intCast(i)) * c.inc).*;
        }

        /// Element `i`'s terms into `r`, unless it is a NaN omitted.
        inline fn addAt(c: Self, r: *P, i: usize) void {
            const a = c.load(i);
            if (omit) {
                if (isNan(T, a)) return;
                r.count += 1;
            }
            c.add(r, a);
        }

        /// `a`'s terms into `r`.
        inline fn add(c: Self, r: *P, a: T) void {
            const W = Wide(T);
            switch (terms) {
                .deviation => if (comptime complex) {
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
                .absolute => if (comptime complex) {
                    const dr = util.rounded(W, @as(W, a.re) - @as(W, c.m.re));
                    const di = util.rounded(W, @as(W, a.im) - @as(W, c.m.im));
                    r.s[0].add(std.math.hypot(dr, di));
                } else {
                    r.s[0].add(@abs(@as(W, a) - @as(W, c.m)));
                },
            }
        }

        /// `m` over a block's lanes: a complex element's parts alternate.
        fn shift(c: Self) V {
            if (comptime !complex) return @splat(c.m);
            const even = std.simd.iota(u32, L) % @as(@Vector(L, u32), @splat(2)) == @as(@Vector(L, u32), @splat(0));
            return @select(f64, even, @as(V, @splat(c.m.re)), @as(V, @splat(c.m.im)));
        }

        /// A block's terms into the lanes.
        inline fn addBlock(c: Self, lanes: *Lanes, x: *const [block]F) void {
            const mv = c.shift();
            inline for (0..vectors) |u| {
                const vf: @Vector(L, F) = x[u * L ..][0..L].*;
                const v: V = if (F == f64) vf else @floatCast(vf);
                const d = v - mv;
                const l = &lanes[u];
                switch (terms) {
                    .deviation => {
                        l[0] += d;
                        l[2] += d * d;
                    },
                    .powers => {
                        const d2 = d * d;
                        l[0] += d;
                        l[1] += d2;
                        l[2] += d2 * d;
                        l[3] += d2 * d2;
                    },
                    .absolute => l[0] += @abs(d),
                }
            }
        }

        /// The lanes into `r`'s sums: the vectors added in order, then the lanes
        /// in order; a complex `Σd`'s parts from the even and odd lanes.
        fn fold(_: Self, r: *P, lanes: Lanes) void {
            inline for (0..comptime terms.count()) |j| {
                var t = lanes[0][j];
                inline for (1..vectors) |u| t += lanes[u][j];
                if (complex and terms == .deviation and j == 0) {
                    // `Σd`'s real part from the even lanes, imaginary the odd
                    inline for (0..2) |half| {
                        var s: f64 = 0;
                        inline for (0..L / 2) |q| s += t[2 * q + half];
                        r.s[half].s = s;
                    }
                } else if (!(terms == .deviation and j == 1)) {
                    var s: f64 = 0;
                    inline for (0..L) |q| s += t[q];
                    r.s[j].s = s;
                }
            }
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
