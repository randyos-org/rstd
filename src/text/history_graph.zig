//! A history's tree laid out for drawing, as `git log --graph` lays out
//! commits: a row per state, the newest first, each in a lane (a column)
//! that runs down to its parent; a state with several children is where
//! their lanes join.

const std = @import("std");
const rstd = @import("rstd");
const History = rstd.text.History;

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
    const parents = try arena.alloc(u64, @intCast(h.last()));
    for (parents, 1..) |*p, seq| p.* = h.parentOf(seq);
    return rowsOf(arena, parents);
}

/// The rows of a tree of states numbered 0 up, each made from a state
/// before it, the one numbered `i + 1` from `parents[i]`; the newest first,
/// in `arena`.
pub fn rowsOf(arena: Allocator, parents: []const u64) Allocator.Error![]Row {
    const last: u64 = parents.len;
    const out = try arena.alloc(Row, @intCast(last + 1));
    // the state each lane runs down to; null for a free lane
    var lanes: std.ArrayList(?u64) = .empty;
    for (out, 0..) |*row, i| {
        const seq = last - i;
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
        lanes.items[at] = if (seq == 0) null else parents[@intCast(seq - 1)];
        row.* = .{ .seq = seq, .lane = at, .cells = cells };
    }
    return out;
}
