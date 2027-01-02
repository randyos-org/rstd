//! A buffer's undo history, a tree as Vim's undo tree is (`:help
//! undo-tree`): each step (a group of replacements, with the selections
//! before and after) has a sequence number, 1 up in the order the steps were
//! made, and a parent, the state it was made from, 0 being the text as it
//! was read. An edit made after an undo starts a new branch, and the old
//! one stays. Undo goes to the parent; redo goes down the branch last taken
//! from there (the last child made or undone from); `older` and `newer` go
//! to the state numbered one less or one more, along whatever branches
//! lead there, as Vim's `g-` and `g+`. A replacement is a record that swaps
//! text in and out of the buffer: undoing it and making it again are the
//! same swap.

const std = @import("std");
const rstd = @import("rstd");
const tree = @import("tree.zig");
const Selection = rstd.text.Selection;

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

/// A step; its sequence number is its index in `groups` plus 1.
pub const Group = struct {
    kind: Kind,
    /// The state it was made from: a step's number, 0 for the text read.
    parent: u64,
    /// The child last made or undone from, which redo goes to; 0 for none.
    last_child: u64 = 0,
    /// Its records are those from the previous group's `end` to this one.
    end: usize,
    before: []Selection,
    primary_before: usize,
    after: []Selection = &.{},
    primary_after: usize = 0,
};

groups: std.ArrayList(Group) = .empty,
records: std.ArrayList(Record) = .empty,
/// The state the text is at: a step's number, 0 for the text read.
current: u64 = 0,
/// The text read's child last made or undone from.
root_child: u64 = 0,
/// Whether the last step takes the next of its kind.
open: bool = false,
/// The state the text was last saved at.
saved_id: u64 = 0,

pub fn deinit(self: *History, gpa: Allocator, spares: *tree.Spares) void {
    for (self.records.items) |r| tree.release(spares, r.out);
    for (self.groups.items) |g| {
        gpa.free(g.before);
        gpa.free(g.after);
    }
    self.groups.deinit(gpa);
    self.records.deinit(gpa);
}

/// The step `seq`, which is not 0.
pub fn group(self: *const History, seq: u64) *Group {
    return &self.groups.items[@intCast(seq - 1)];
}

/// The state the text is at; 0 before the first step.
pub fn currentId(self: *const History) u64 {
    return self.current;
}

/// The number of the last step made; 0 for none.
pub fn last(self: *const History) u64 {
    return self.groups.items.len;
}

/// The parent of state `seq`; `seq` is not 0.
pub fn parentOf(self: *const History, seq: u64) u64 {
    return self.group(seq).parent;
}

/// The child redo goes to from state `seq`; 0 for none.
pub fn lastChildOf(self: *const History, seq: u64) u64 {
    return if (seq == 0) self.root_child else self.group(seq).last_child;
}

pub fn setLastChild(self: *History, seq: u64, child: u64) void {
    if (seq == 0) self.root_child = child else self.group(seq).last_child = child;
}

/// Whether state `seq` is `ancestor` or was made from it, down any branch.
pub fn descends(self: *const History, seq: u64, ancestor: u64) bool {
    // a parent is always made before its children
    var s = seq;
    while (s > ancestor) s = self.parentOf(s);
    return s == ancestor;
}

pub fn canUndo(self: *const History) bool {
    return self.current != 0;
}

pub fn canRedo(self: *const History) bool {
    return self.lastChildOf(self.current) != 0;
}

/// The first record of step `seq`.
pub fn recordStart(self: *const History, seq: u64) usize {
    return if (seq <= 1) 0 else self.group(seq - 1).end;
}

/// The steps from state `from` to state `to`, in `gpa`: the steps undone,
/// from `from` up to the state both come from, then the steps made, down
/// to `to`. Both are at most `last()`.
pub fn path(self: *const History, gpa: Allocator, from: u64, to: u64) Allocator.Error!Path {
    // the states above `to`, itself included, nearest first
    var down: std.ArrayList(u64) = .empty;
    errdefer down.deinit(gpa);
    var s = to;
    while (true) {
        try down.append(gpa, s);
        if (s == 0) break;
        s = self.parentOf(s);
    }
    var up: std.ArrayList(u64) = .empty;
    errdefer up.deinit(gpa);
    var f = from;
    const meet = while (true) {
        if (std.mem.findScalar(u64, down.items, f)) |i| break i;
        try up.append(gpa, f);
        f = self.parentOf(f);
    };
    // the states below where they meet, from the top
    down.shrinkRetainingCapacity(meet);
    std.mem.reverse(u64, down.items);
    return .{ .undo = try up.toOwnedSlice(gpa), .redo = try down.toOwnedSlice(gpa) };
}

/// The steps between two states: undo each of `undo` in order, then make
/// each of `redo`.
pub const Path = struct {
    undo: []u64,
    redo: []u64,

    pub fn deinit(self: Path, gpa: Allocator) void {
        gpa.free(self.undo);
        gpa.free(self.redo);
    }
};
