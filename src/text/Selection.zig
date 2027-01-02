//! A cursor and its mark, the other end of its selection, as byte offsets;
//! and the ordering of several of them.

const std = @import("std");
const rstd = @import("rstd");
const Range = rstd.text.Range;

const Selection = @This();

cursor: u64 = 0,
mark: u64 = 0,
/// The column a move up or down keeps to, when the line moved to is long
/// enough; the caller's unit (bytes, characters or pixels).
goal: ?u64 = null,

pub fn at(offset: u64) Selection {
    return .{ .cursor = offset, .mark = offset };
}

pub fn range(self: Selection) Range {
    return .of(self.cursor, self.mark);
}

pub fn isEmpty(self: Selection) bool {
    return self.cursor == self.mark;
}

fn lessThan(_: void, a: Selection, b: Selection) bool {
    const ra = a.range();
    const rb = b.range();
    return ra.min < rb.min or (ra.min == rb.min and ra.max < rb.max);
}

/// Sorts `list` by place and merges the selections that overlap or are at
/// the same place; returns the new index of the one at `primary`, or of the
/// one it was merged into. A merged selection keeps the direction of the
/// first of its parts.
pub fn normalize(list: *std.ArrayList(Selection), primary: usize) usize {
    if (list.items.len == 0) return 0;
    const key = list.items[@min(primary, list.items.len - 1)];
    std.mem.sort(Selection, list.items, {}, lessThan);
    var out: usize = 0;
    var new_primary: usize = 0;
    for (list.items, 0..) |s, i| {
        if (i != 0) {
            const prev = &list.items[out - 1];
            const pr = prev.range();
            const r = s.range();
            if (r.min < pr.max or (r.min == pr.min and r.max == pr.max) or (pr.min == pr.max and r.min == pr.max)) {
                const merged: Range = .{ .min = pr.min, .max = @max(pr.max, r.max) };
                if (prev.cursor >= prev.mark) {
                    prev.* = .{ .cursor = merged.max, .mark = merged.min, .goal = prev.goal };
                } else {
                    prev.* = .{ .cursor = merged.min, .mark = merged.max, .goal = prev.goal };
                }
                if (std.meta.eql(s, key)) new_primary = out - 1;
                continue;
            }
        }
        list.items[out] = s;
        if (std.meta.eql(s, key)) new_primary = out;
        out += 1;
    }
    list.shrinkRetainingCapacity(out);
    return new_primary;
}

/// `offset` after `min..max` was replaced by `new_len` bytes: past the
/// range it moves by the difference, inside it goes to the range's start.
pub fn mapOffset(offset: u64, min: u64, max: u64, new_len: u64) u64 {
    if (offset >= max) return offset - (max - min) + new_len;
    if (offset > min) return min;
    return offset;
}
