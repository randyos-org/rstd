//! The N-d arrays' reductions along a dimension (`__root__.zig`): the reduced
//! dimension kept as 1, as MATLAB's `sum(A, dim)`, so results broadcast back.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../../kernels/lapack/ops.zig");
const api = @import("../../kernels/blas/blas1/api.zig");
const strided = rstd.math.kernels.blas.strided;
const array = rstd.math.linalg.array;
const iterator = @import("iterator.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Array = array.Array;
const Elem = array.Elem;
const Iterator = iterator.Iterator;
const Layout = iterator.Layout;
const ConstStrided = strided.ConstStrided;

pub const ReduceError = Allocator.Error || Io.Cancelable || error{DimensionOutOfRange};

const How = enum { sum, prod, max, min, mean };

/// The sums along `dim`, by the BLAS `sum` (`blas1/api.zig`): the same bits
/// at any worker count. Complex sums add the real and imaginary parts apart.
pub fn sumDim(allocator: Allocator, io: Io, v: anytype, dim: u8) ReduceError!Array(Elem(@TypeOf(v))) {
    return reduce(allocator, io, v, dim, .sum);
}

/// `sumDim` over the count along `dim` (NaN where it is 0, as `0 / 0`).
pub fn meanDim(allocator: Allocator, io: Io, v: anytype, dim: u8) ReduceError!Array(Elem(@TypeOf(v))) {
    return reduce(allocator, io, v, dim, .mean);
}

/// The products along `dim`, in index order; 1 for none.
pub fn prodDim(allocator: Allocator, io: Io, v: anytype, dim: u8) ReduceError!Array(Elem(@TypeOf(v))) {
    return reduce(allocator, io, v, dim, .prod);
}

/// The largest along `dim`, NaNs passed over as MATLAB's `max` does: NaN
/// only where every one is (or there are none). Real types only.
pub fn maxDim(allocator: Allocator, io: Io, v: anytype, dim: u8) ReduceError!Array(Elem(@TypeOf(v))) {
    return reduce(allocator, io, v, dim, .max);
}

/// The smallest along `dim`, as `maxDim`.
pub fn minDim(allocator: Allocator, io: Io, v: anytype, dim: u8) ReduceError!Array(Elem(@TypeOf(v))) {
    return reduce(allocator, io, v, dim, .min);
}

fn reduce(allocator: Allocator, io: Io, v: anytype, dim: u8, comptime how: How) ReduceError!Array(Elem(@TypeOf(v))) {
    const T = Elem(@TypeOf(v));
    if (comptime types.isComplex(T) and (how == .max or how == .min)) @compileError("rstd.math.linalg: maxDim and minDim take real arrays");
    if (dim >= v.shape.rank) return error.DimensionOutOfRange;
    var shape = v.shape;
    shape.dims[dim] = 1;
    const r = Array(T).init(allocator, shape.dims[0..shape.rank]) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        // the rank came from `v`
        error.RankTooHigh => unreachable,
    };
    errdefer {
        var owned = r;
        owned.deinit(allocator);
    }
    const n = v.shape.dims[dim];
    const s = v.strides[dim];
    // each result's line of `v` starts where `v`'s index along `dim` is 0
    var it = Iterator(2).init(shape, .{ Layout.of(r.view()), Layout.of(v) });
    while (it.next()) |at| r.data[at[0]] = switch (how) {
        .sum => try lineSum(io, T, v.data, at[1], n, s),
        .mean => ops.divReal(T, try lineSum(io, T, v.data, at[1], n, s), @floatFromInt(n)),
        .prod => lineProd(T, v.data, at[1], n, s),
        .max, .min => lineExtreme(T, how == .max, v.data, at[1], n, s),
    };
    return r;
}

fn position(p: usize, i: usize, s: isize) usize {
    return @intCast(@as(isize, @intCast(p)) + @as(isize, @intCast(i)) * s);
}

/// The `n` elements from `p`, `s` apart, as the BLAS views them: the slice
/// they span, first element last in memory for a negative `s`.
fn line(comptime F: type, data: []const F, p: usize, n: usize, s: isize) ConstStrided(F) {
    const last = position(p, n - 1, s);
    return .{ .data = data[@min(p, last) .. @max(p, last) + 1], .n = n, .stride = s };
}

fn lineSum(io: Io, comptime T: type, data: []const T, p: usize, n: usize, s: isize) Io.Cancelable!T {
    if (n == 0) return ops.zero(T);
    if (s == 0) {
        // broadcast: the one element `n` times, in order
        var t = ops.zero(T);
        for (0..n) |_| t = ops.add(T, t, data[p]);
        return t;
    }
    if (comptime !types.isComplex(T)) return api.sum(io, T, line(T, data, p, n, s));
    const F = types.Float(T);
    const floats = @as([*]const F, @ptrCast(data.ptr))[0 .. 2 * data.len];
    const re = try api.sum(io, F, line(F, floats, 2 * p, n, 2 * s));
    const im = try api.sum(io, F, line(F, floats, 2 * p + 1, n, 2 * s));
    return .init(re, im);
}

fn lineProd(comptime T: type, data: []const T, p: usize, n: usize, s: isize) T {
    var t = ops.one(T);
    for (0..n) |i| t = ops.mul(T, t, data[position(p, i, s)]);
    return t;
}

fn lineExtreme(comptime T: type, comptime max: bool, data: []const T, p: usize, n: usize, s: isize) T {
    var best = std.math.nan(T);
    for (0..n) |i| {
        const x = data[position(p, i, s)];
        if (std.math.isNan(x)) continue;
        if (std.math.isNan(best) or (if (max) x > best else x < best)) best = x;
    }
    return best;
}
