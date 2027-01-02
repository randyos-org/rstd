//! N-d arrays beside `Mat(T)` (src/math/linalg/design.md, "Planned: N-d
//! arrays"): `StaticArray` (comptime shape) and `Array` with its views,
//! column-major (the first index varies fastest), up to `max_rank`: the
//! types, `Array`'s storage, the views (no copies) and, in `array/`, the
//! iterator, the copies, element-wise operations and reductions along a
//! dimension.

const std = @import("std");
const rstd = @import("rstd");
const matrix = rstd.math.linalg.matrix;
const iterator = @import("iterator.zig");
const aops = @import("ops.zig");
const reduce = @import("reduce.zig");

const Allocator = std.mem.Allocator;

pub const max_rank = 8;

/// A shape: `dims[0..rank]`, the rest unused.
pub const Shape = struct {
    dims: [max_rank]usize = @splat(1),
    rank: u8,

    pub fn init(dims: []const usize) error{RankTooHigh}!Shape {
        if (dims.len > max_rank) return error.RankTooHigh;
        var s: Shape = .{ .rank = @intCast(dims.len) };
        @memcpy(s.dims[0..dims.len], dims);
        return s;
    }

    pub fn count(s: Shape) usize {
        var n: usize = 1;
        for (s.dims[0..s.rank]) |d| n *= d;
        return n;
    }
};

pub const Range = struct { start: usize, end: usize, step: isize = 1 };
pub const Index = union(enum) { all, at: usize, range: Range };

/// A comptime shape (`.{ 4, 4, 3 }`), a value with no allocator.
pub fn StaticArray(comptime dims: anytype, comptime T: type) type {
    const ds: [dims.len]usize = dims;
    if (ds.len > max_rank) @compileError("rstd.math.linalg: StaticArray of rank past max_rank");
    var n: usize = 1;
    for (ds) |d| n *= d;
    const count = n;
    return struct {
        data: [count]T,

        pub const shape: [ds.len]usize = ds;
    };
}

/// A borrowed array: `data[Σ index[k] strides[k]]`. `ConstArrayView` is its
/// read-only form.
pub fn ArrayView(comptime T: type) type {
    return ViewOf(T, false);
}

pub fn ConstArrayView(comptime T: type) type {
    return ViewOf(T, true);
}

pub const SliceError = error{ IndexOutOfRange, RankMismatch };
pub const PermuteError = error{InvalidPermutation};
pub const ReshapeError = error{ CountMismatch, NotContiguous, RankTooHigh };
pub const BroadcastError = error{ RankMismatch, DimensionMismatch };
pub const AsMatrixError = error{ RankMismatch, NotColumnMajor };

fn ViewOf(comptime T: type, comptime read_only: bool) type {
    return struct {
        data: if (read_only) []const T else []T,
        shape: Shape,
        strides: [max_rank]isize,
        /// Where index 0 is in `data`: a negative stride reaches below it.
        offset: usize = 0,

        const Self = @This();

        /// The element at `index` (one per dimension, each in range).
        pub fn at(v: Self, index: []const usize) T {
            return v.data[v.position(index)];
        }

        /// `index`'s position in `data`.
        pub fn position(v: Self, index: []const usize) usize {
            std.debug.assert(index.len == v.shape.rank);
            var p: isize = @intCast(v.offset);
            for (index, 0..) |i, k| p += @as(isize, @intCast(i)) * v.strides[k];
            return @intCast(p);
        }

        /// A view of `indices`, one per dimension, no copy: `.at` keeps its
        /// dimension as 1, as MATLAB's `A(2, :)` (`squeeze` drops them). A
        /// range is the half-open `start..end` (`end` at most the dimension)
        /// taken every `step`; a negative step takes it from the top down
        /// (`end - 1`, `end - 1 + step`, ...). A step of 0 is out of range.
        pub fn slice(v: Self, indices: []const Index) SliceError!Self {
            if (indices.len != v.shape.rank) return error.RankMismatch;
            var r = v;
            var offset: isize = @intCast(v.offset);
            for (indices, 0..) |index, k| {
                const dim = v.shape.dims[k];
                switch (index) {
                    .all => {},
                    .at => |i| {
                        if (i >= dim) return error.IndexOutOfRange;
                        offset += @as(isize, @intCast(i)) * v.strides[k];
                        r.shape.dims[k] = 1;
                    },
                    .range => |g| {
                        if (g.start > g.end or g.end > dim or g.step == 0) return error.IndexOutOfRange;
                        const step: usize = @abs(g.step);
                        const n = (g.end - g.start + step - 1) / step;
                        const first = if (g.step > 0) g.start else g.end -| 1;
                        if (n > 0) offset += @as(isize, @intCast(first)) * v.strides[k];
                        r.shape.dims[k] = n;
                        r.strides[k] = v.strides[k] * g.step;
                    },
                }
            }
            r.offset = @intCast(offset);
            return r;
        }

        /// MATLAB's `permute`: dimension `k` of the result is `v`'s
        /// `order[k]`; `order` holds each of `0..rank` once.
        pub fn permute(v: Self, order: []const u8) PermuteError!Self {
            if (order.len != v.shape.rank) return error.InvalidPermutation;
            var seen: [max_rank]bool = @splat(false);
            var r = v;
            for (order, 0..) |o, k| {
                if (o >= v.shape.rank or seen[o]) return error.InvalidPermutation;
                seen[o] = true;
                r.shape.dims[k] = v.shape.dims[o];
                r.strides[k] = v.strides[o];
            }
            return r;
        }

        /// The same elements in column-major order as the shape `dims`; only
        /// for a view whose elements are contiguous in that order
        /// (`error.NotContiguous`: copy it first).
        pub fn reshape(v: Self, dims: []const usize) ReshapeError!Self {
            const shape = try Shape.init(dims);
            if (shape.count() != v.shape.count()) return error.CountMismatch;
            if (!v.contiguous()) return error.NotContiguous;
            return .{ .data = v.data, .shape = shape, .strides = columnMajor(shape), .offset = v.offset };
        }

        /// Whether the elements are contiguous in column-major order: each
        /// dimension past 1 steps by the product of the ones before.
        pub fn contiguous(v: Self) bool {
            if (v.shape.count() == 0) return true;
            var want: isize = 1;
            for (0..v.shape.rank) |k| {
                const d = v.shape.dims[k];
                if (d > 1 and v.strides[k] != want) return false;
                want *= @intCast(d);
            }
            return true;
        }

        /// The dimensions past 1 alone, in order: a rank-0 view of one
        /// element where every dimension is 1.
        pub fn squeeze(v: Self) Self {
            var r = v;
            var rank: u8 = 0;
            for (0..v.shape.rank) |k| if (v.shape.dims[k] != 1) {
                r.shape.dims[rank] = v.shape.dims[k];
                r.strides[rank] = v.strides[k];
                rank += 1;
            };
            for (rank..max_rank) |k| {
                r.shape.dims[k] = 1;
                r.strides[k] = 0;
            }
            r.shape.rank = rank;
            return r;
        }

        /// The view over `shape`, each dimension of 1 expanding to `shape`'s
        /// by a stride of 0; the others must equal `shape`'s.
        pub fn broadcastTo(v: Self, shape: Shape) BroadcastError!Self {
            if (v.shape.rank != shape.rank) return error.RankMismatch;
            var r = v;
            for (0..shape.rank) |k| {
                const d = v.shape.dims[k];
                if (d == shape.dims[k]) continue;
                if (d != 1) return error.DimensionMismatch;
                r.shape.dims[k] = shape.dims[k];
                r.strides[k] = 0;
            }
            return r;
        }

        /// Rank 2 with a first stride of 1 and a second at least the rows,
        /// as a matrix view (`ld` the second stride).
        pub fn asMatrix(v: Self) AsMatrixError!(if (read_only) matrix.ConstView(T) else matrix.View(T)) {
            if (v.shape.rank != 2) return error.RankMismatch;
            const rows = v.shape.dims[0];
            const cols = v.shape.dims[1];
            if (rows == 0 or cols == 0) return .{ .data = v.data[0..0], .rows = rows, .cols = cols, .ld = @max(rows, 1) };
            if (rows > 1 and v.strides[0] != 1) return error.NotColumnMajor;
            const ld: usize = if (cols == 1) rows else std.math.cast(usize, v.strides[1]) orelse return error.NotColumnMajor;
            if (ld < rows) return error.NotColumnMajor;
            return .{ .data = v.data[v.offset..][0 .. (cols - 1) * ld + rows], .rows = rows, .cols = cols, .ld = ld };
        }
    };
}

/// Column-major strides for `shape`: each the product of the dimensions
/// before.
fn columnMajor(shape: Shape) [max_rank]isize {
    var strides: [max_rank]isize = @splat(0);
    var s: isize = 1;
    for (0..shape.rank) |k| {
        strides[k] = s;
        s *= @intCast(shape.dims[k]);
    }
    return strides;
}

/// An owned array, contiguous and column-major.
pub fn Array(comptime T: type) type {
    return struct {
        data: []T,
        shape: Shape,

        const Self = @This();

        pub fn init(allocator: Allocator, dims: []const usize) (Allocator.Error || error{RankTooHigh})!Self {
            const shape = try Shape.init(dims);
            return .{ .data = try allocator.alloc(T, shape.count()), .shape = shape };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.data);
            self.* = undefined;
        }

        /// The whole array as a view: strides by the dimensions before.
        pub fn view(self: Self) ArrayView(T) {
            return .{ .data = self.data, .shape = self.shape, .strides = columnMajor(self.shape) };
        }
    };
}

/// The shape both broadcast to: equal ranks, each pair of dimensions equal
/// or one of them 1 (never padded; design.md's Broadcasting).
pub fn broadcastShape(a: Shape, b: Shape) BroadcastError!Shape {
    if (a.rank != b.rank) return error.RankMismatch;
    var s: Shape = .{ .rank = a.rank };
    for (0..a.rank) |k| {
        const x = a.dims[k];
        const y = b.dims[k];
        s.dims[k] = if (x == y or y == 1) x else if (x == 1) y else return error.DimensionMismatch;
    }
    return s;
}

/// The element type of a view or array: its `data`'s.
pub fn Elem(comptime V: type) type {
    return @typeInfo(@FieldType(V, "data")).pointer.child;
}

pub const Layout = iterator.Layout;
pub const Iterator = iterator.Iterator;
pub const copy = aops.copy;
pub const map = aops.map;
pub const zip = aops.zip;
pub const cat = aops.cat;
pub const CatError = aops.CatError;
pub const repmat = aops.repmat;
pub const ReduceError = reduce.ReduceError;
pub const sumDim = reduce.sumDim;
pub const meanDim = reduce.meanDim;
pub const prodDim = reduce.prodDim;
pub const maxDim = reduce.maxDim;
pub const minDim = reduce.minDim;

test {
    _ = @import("../_test/array.zig");
    _ = @import("../_test/array_ops.zig");
}
