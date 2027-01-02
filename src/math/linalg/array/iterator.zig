//! Walks views of one shape in column-major order (`__root__.zig`).

const std = @import("std");
const rstd = @import("rstd");
const array = rstd.math.linalg.array;

const max_rank = array.max_rank;
const Shape = array.Shape;

/// Where a view's elements are: its strides and the position of index 0.
pub const Layout = struct {
    strides: [max_rank]isize,
    offset: usize,

    pub fn of(v: anytype) Layout {
        return .{ .strides = v.strides, .offset = v.offset };
    }
};

/// The positions in `data` of the same element of `n` views over `shape`,
/// one element at a time in column-major order (the first index fastest):
/// views of different shapes are broadcast to `shape` first.
pub fn Iterator(comptime n: usize) type {
    return struct {
        shape: Shape,
        strides: [n][max_rank]isize,
        pos: [n]isize,
        index: [max_rank]usize = @splat(0),
        left: usize,

        const Self = @This();

        pub fn init(shape: Shape, layouts: [n]Layout) Self {
            var it: Self = .{ .shape = shape, .strides = undefined, .pos = undefined, .left = shape.count() };
            for (layouts, 0..) |l, v| {
                it.strides[v] = l.strides;
                it.pos[v] = @intCast(l.offset);
            }
            return it;
        }

        /// The next element's position in each view, or null past the last.
        pub fn next(it: *Self) ?[n]usize {
            if (it.left == 0) return null;
            var at: [n]usize = undefined;
            for (0..n) |v| at[v] = @intCast(it.pos[v]);
            it.left -= 1;
            if (it.left > 0) it.advance();
            return at;
        }

        fn advance(it: *Self) void {
            for (0..it.shape.rank) |k| {
                it.index[k] += 1;
                for (0..n) |v| it.pos[v] += it.strides[v][k];
                if (it.index[k] < it.shape.dims[k]) return;
                // carry: back to the start of this dimension
                const d: isize = @intCast(it.shape.dims[k]);
                for (0..n) |v| it.pos[v] -= d * it.strides[v][k];
                it.index[k] = 0;
            }
        }
    };
}
