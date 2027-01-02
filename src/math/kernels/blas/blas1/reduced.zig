//! `sum`, `asum` and `dot` over an accumulator type (`compensated.Acc`,
//! `binned.Binned`): portable code, chunked as the plain sums are, each
//! chunk's accumulator merged in chunk order, so the bits depend on neither
//! the worker count nor the order.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../util.zig");
const threading = @import("../threading/__root__.zig");
const core = @import("interface/__root__.zig");

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;

/// The type the accumulators work in: `f64` for `f32`.
pub fn Wide(comptime T: type) type {
    return if (Float(T) == f32) f64 else Float(T);
}

/// An accumulator over `W`: `add(*A, W)`, `merge(A, A) A`, `value(A) W`.
pub const Accumulator = fn (comptime W: type) type;

/// The real and imaginary accumulators; `im` unused for real `T`.
fn Pair(comptime Acc: Accumulator, comptime T: type) type {
    return struct {
        re: Acc(Wide(T)) = .{},
        im: Acc(Wide(T)) = .{},

        fn merge(a: @This(), b: @This()) @This() {
            return .{ .re = a.re.merge(b.re), .im = a.im.merge(b.im) };
        }
    };
}

const Op = enum { sum, asum, dot, dotc };

/// The vectors from element 0 at their strides, and the op.
fn Ctx(comptime Acc: Accumulator, comptime T: type, comptime op: Op) type {
    return struct {
        x: [*]const T,
        incx: isize,
        y: [*]const T,
        incy: isize,

        const P = Pair(Acc, T);

        fn at(p: [*]const T, i: usize, inc: isize) T {
            return util.at(T, @constCast(p), @as(i64, @intCast(i)) * inc).*;
        }

        fn part(c: @This(), ch: threading.Chunk) P {
            const W = Wide(T);
            var r: P = .{};
            for (ch.start..ch.end) |i| {
                const a = at(c.x, i, c.incx);
                switch (op) {
                    .sum => if (comptime isComplex(T)) {
                        r.re.add(a.re);
                        r.re.add(a.im);
                    } else r.re.add(a),
                    .asum => if (comptime isComplex(T)) {
                        r.re.add(@abs(a.re));
                        r.re.add(@abs(a.im));
                    } else r.re.add(@abs(a)),
                    .dot, .dotc => {
                        const b = at(c.y, i, c.incy);
                        if (comptime isComplex(T)) {
                            const ar: W = a.re;
                            const ai: W = if (op == .dotc) -a.im else a.im;
                            const br: W = b.re;
                            const bi: W = b.im;
                            r.re.add(util.rounded(W, ar * br));
                            r.re.add(util.rounded(W, -(ai * bi)));
                            r.im.add(util.rounded(W, ar * bi));
                            r.im.add(util.rounded(W, ai * br));
                        } else r.re.add(util.rounded(W, @as(W, a) * @as(W, b)));
                    },
                }
            }
            return r;
        }
    };
}

fn reduce(io: Io, comptime Acc: Accumulator, comptime T: type, comptime op: Op, comptime family: threading.Family, n: usize, ctx: Ctx(Acc, T, op)) Io.Cancelable!Pair(Acc, T) {
    const C = Ctx(Acc, T, op);
    // f32 and f64 thread, as the plain sums; wider types run in one chunk
    const F = Float(T);
    if ((F != f32 and F != f64) or types.isExtended(F) or threading.serial(family, T, n)) return C.part(ctx, .{ .index = 0, .start = 0, .end = n });
    const p = threading.plan(family, T, n, n, .even, core.quantum);
    return threading.reduce(io, &p, C.P, ctx, C.part, C.P.merge);
}

/// The sum of `x`, of `re + im` for complex.
pub fn sum(io: Io, comptime Acc: Accumulator, comptime T: type, n: usize, x: [*]const T, incx: isize) Io.Cancelable!Float(T) {
    if (n == 0) return 0;
    const r = try reduce(io, Acc, T, .sum, .asum, n, .{ .x = x, .incx = incx, .y = x, .incy = incx });
    return @floatCast(r.re.value());
}

/// The sum of `|x|`, of `|re| + |im|` for complex.
pub fn asum(io: Io, comptime Acc: Accumulator, comptime T: type, n: usize, x: [*]const T, incx: isize) Io.Cancelable!Float(T) {
    if (n == 0) return 0;
    const r = try reduce(io, Acc, T, .asum, .asum, n, .{ .x = x, .incx = incx, .y = x, .incy = incx });
    return @floatCast(r.re.value());
}

/// `dot` (`conj` for `dotc`), each product rounded once.
pub fn dot(io: Io, comptime Acc: Accumulator, comptime T: type, comptime conj: bool, n: usize, x: [*]const T, incx: isize, y: [*]const T, incy: isize) Io.Cancelable!T {
    if (n == 0) return if (comptime isComplex(T)) .init(0, 0) else 0;
    const r = try reduce(io, Acc, T, if (conj) .dotc else .dot, .dot, n, .{ .x = x, .incx = incx, .y = y, .incy = incy });
    if (comptime isComplex(T)) return .init(@floatCast(r.re.value()), @floatCast(r.im.value()));
    return @floatCast(r.re.value());
}
