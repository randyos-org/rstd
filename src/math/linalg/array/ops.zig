//! The N-d arrays' copies and element-wise operations (`__root__.zig`).

const std = @import("std");
const rstd = @import("rstd");
const array = rstd.math.linalg.array;
const iterator = @import("iterator.zig");

const Allocator = std.mem.Allocator;
const max_rank = array.max_rank;
const Shape = array.Shape;
const Array = array.Array;
const ConstArrayView = array.ConstArrayView;
const Elem = array.Elem;
const Iterator = iterator.Iterator;
const Layout = iterator.Layout;

/// `v`'s elements in a new contiguous array, column-major: `reshape`'s
/// copying form.
pub fn copy(allocator: Allocator, v: anytype) Allocator.Error!Array(Elem(@TypeOf(v))) {
    const r = Array(Elem(@TypeOf(v))).init(allocator, v.shape.dims[0..v.shape.rank]) catch |e| return narrow(e);
    var it = Iterator(1).init(v.shape, .{Layout.of(v)});
    var i: usize = 0;
    while (it.next()) |at| : (i += 1) r.data[i] = v.data[at[0]];
    return r;
}

/// `out[i] := f(a[i])` over `out`'s shape, `a` broadcast to it.
pub fn map(out: anytype, a: anytype, comptime f: anytype) error{DimensionMismatch}!void {
    const av = try broadcast(a, out.shape);
    var it = Iterator(2).init(out.shape, .{ Layout.of(out), Layout.of(av) });
    while (it.next()) |at| out.data[at[0]] = f(av.data[at[1]]);
}

/// `out[i] := f(a[i], b[i])` over `out`'s shape, `a` and `b` broadcast to
/// it. `out` may be `a` or `b` itself, but not a view that overlaps them
/// otherwise.
pub fn zip(out: anytype, a: anytype, b: anytype, comptime f: anytype) error{DimensionMismatch}!void {
    const av = try broadcast(a, out.shape);
    const bv = try broadcast(b, out.shape);
    var it = Iterator(3).init(out.shape, .{ Layout.of(out), Layout.of(av), Layout.of(bv) });
    while (it.next()) |at| out.data[at[0]] = f(av.data[at[1]], bv.data[at[2]]);
}

/// `v` broadcast to `shape`; a rank that differs is a dimension mismatch.
fn broadcast(v: anytype, shape: Shape) error{DimensionMismatch}!@TypeOf(v) {
    return v.broadcastTo(shape) catch error.DimensionMismatch;
}

pub const CatError = Allocator.Error || error{ NoParts, RankMismatch, DimensionMismatch, DimensionOutOfRange };

/// MATLAB's `cat`: `parts` one after another along dimension `dim`, their
/// other dimensions equal.
pub fn cat(comptime T: type, allocator: Allocator, dim: u8, parts: []const ConstArrayView(T)) CatError!Array(T) {
    if (parts.len == 0) return error.NoParts;
    const rank = parts[0].shape.rank;
    if (dim >= rank) return error.DimensionOutOfRange;
    var shape = parts[0].shape;
    shape.dims[dim] = 0;
    for (parts) |p| {
        if (p.shape.rank != rank) return error.RankMismatch;
        for (0..rank) |k| if (k != dim and p.shape.dims[k] != shape.dims[k]) return error.DimensionMismatch;
        shape.dims[dim] += p.shape.dims[dim];
    }
    const r = Array(T).init(allocator, shape.dims[0..rank]) catch |e| return narrow(e);
    const whole = r.view();
    var start: usize = 0;
    for (parts) |p| {
        var into = whole;
        into.shape = p.shape;
        into.offset = start * @as(usize, @intCast(whole.strides[dim]));
        var it = Iterator(2).init(p.shape, .{ Layout.of(into), Layout.of(p) });
        while (it.next()) |at| r.data[at[0]] = p.data[at[1]];
        start += p.shape.dims[dim];
    }
    return r;
}

/// MATLAB's `repmat`: `v` repeated `counts[k]` times along dimension `k`.
pub fn repmat(allocator: Allocator, v: anytype, counts: []const usize) (Allocator.Error || error{RankMismatch})!Array(Elem(@TypeOf(v))) {
    const rank = v.shape.rank;
    if (counts.len != rank) return error.RankMismatch;
    var dims: [max_rank]usize = undefined;
    for (0..rank) |k| dims[k] = v.shape.dims[k] * counts[k];
    const r = Array(Elem(@TypeOf(v))).init(allocator, dims[0..rank]) catch |e| return narrow(e);
    if (r.data.len == 0) return r;
    const whole = r.view();
    // each copy of `v` is a block of the result at a multiple of its shape
    var block: [max_rank]usize = @splat(0);
    while (true) {
        var into = whole;
        into.shape = v.shape;
        var offset: usize = 0;
        for (0..rank) |k| offset += block[k] * v.shape.dims[k] * @as(usize, @intCast(whole.strides[k]));
        into.offset = offset;
        var it = Iterator(2).init(v.shape, .{ Layout.of(into), Layout.of(v) });
        while (it.next()) |at| r.data[at[0]] = v.data[at[1]];
        // the next block, column-major
        var k: usize = 0;
        while (k < rank) : (k += 1) {
            block[k] += 1;
            if (block[k] < counts[k]) break;
            block[k] = 0;
        }
        if (k == rank) break;
    }
    return r;
}

/// `Array.init`'s errors past a shape that came from a view: its rank fits.
fn narrow(e: (Allocator.Error || error{RankTooHigh})) Allocator.Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.RankTooHigh => unreachable,
    };
}
