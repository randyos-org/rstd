//! A buffer's undo history: steps (groups of replacements, with the
//! selections before and after), of which the last `undone` were undone
//! and can be made again. A replacement is a record that swaps text in and
//! out of the buffer: undoing it and making it again are the same swap.

const std = @import("std");
const tree = @import("tree.zig");
const Selection = @import("Selection.zig");

const Allocator = std.mem.Allocator;
const Node = tree.Node;

const History = @This();

/// What a step did, for joining the next one of the same kind to it.
pub const Kind = enum { other, typing, deleting };

pub const Record = struct {
    at: u64,
    /// The text the record took out, while it is out of the buffer.
    out: ?*Node,
    out_len: u64,
    /// The length of the text it put in.
    in_len: u64,
};

pub const Group = struct {
    id: u64,
    kind: Kind,
    /// Its records are those from the previous group's `end` to this one.
    end: usize,
    before: []Selection,
    primary_before: usize,
    after: []Selection = &.{},
    primary_after: usize = 0,
};

groups: std.ArrayList(Group) = .empty,
records: std.ArrayList(Record) = .empty,
/// The steps at the end that are undone.
undone: usize = 0,
/// Whether the last step takes the next of its kind.
open: bool = false,
next_id: u64 = 1,
/// The step the text was last saved after; 0 for none.
saved_id: u64 = 0,

pub fn deinit(self: *History, gpa: Allocator, spares: *tree.Spares) void {
    self.dropFrom(gpa, spares, 0);
    self.groups.deinit(gpa);
    self.records.deinit(gpa);
}

/// The steps done, not undone.
pub fn done(self: *const History) usize {
    return self.groups.items.len - self.undone;
}

/// The step the text is at; 0 before the first.
pub fn currentId(self: *const History) u64 {
    const n = self.done();
    return if (n == 0) 0 else self.groups.items[n - 1].id;
}

/// The first record of group `i`.
pub fn recordStart(self: *const History, i: usize) usize {
    return if (i == 0) 0 else self.groups.items[i - 1].end;
}

/// Drops the steps undone, which can no longer be made again.
pub fn dropUndone(self: *History, gpa: Allocator, spares: *tree.Spares) void {
    self.dropFrom(gpa, spares, self.done());
    self.undone = 0;
}

fn dropFrom(self: *History, gpa: Allocator, spares: *tree.Spares, first: usize) void {
    const record_start = self.recordStart(first);
    for (self.records.items[record_start..]) |r| tree.release(spares, r.out);
    self.records.shrinkRetainingCapacity(record_start);
    for (self.groups.items[first..]) |g| {
        gpa.free(g.before);
        gpa.free(g.after);
    }
    self.groups.shrinkRetainingCapacity(first);
}
