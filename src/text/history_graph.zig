//! A history's tree laid out for drawing, as `git log --graph` lays out
//! commits: a row per state, the newest first, each in a lane (a column)
//! that runs down to its parent; a state with several children is where
//! their lanes join.

const std = @import("std");
const History = @import("History.zig");

const Allocator = std.mem.Allocator;

/// What a row shows in each lane.
pub const Cell = enum {
    empty,
    /// A lane passing by, on its way to a state further down.
    line,
    /// The row's state.
    node,
    /// A lane that ends here, joining the row's state from the right.
    join,
};

pub const Row = struct {
    /// The state: a step's number, 0 for the text as it was read.
    seq: u64,
    /// The lane of its node.
    lane: usize,
    cells: []Cell,
};

/// The rows of `h`'s states, the newest first, in `arena`.
pub fn rows(arena: Allocator, h: *const History) Allocator.Error![]Row {
    const out = try arena.alloc(Row, @intCast(h.last() + 1));
    // the state each lane runs down to; null for a free lane
    var lanes: std.ArrayList(?u64) = .empty;
    for (out, 0..) |*row, i| {
        const seq = h.last() - i;
        var lane: ?usize = null;
        for (lanes.items, 0..) |want, j| {
            if (want == seq) {
                lane = j;
                break;
            }
        }
        const at = lane orelse for (lanes.items, 0..) |want, j| {
            if (want == null) break j;
        } else blk: {
            try lanes.append(arena, null);
            break :blk lanes.items.len - 1;
        };
        const cells = try arena.alloc(Cell, lanes.items.len);
        for (cells, lanes.items, 0..) |*c, want, j| {
            c.* = if (j == at) .node else if (want == seq) .join else if (want != null) .line else .empty;
        }
        for (lanes.items) |*want| if (want.* == seq) {
            want.* = null;
        };
        lanes.items[at] = if (seq == 0) null else h.parentOf(seq);
        row.* = .{ .seq = seq, .lane = at, .cells = cells };
    }
    return out;
}
