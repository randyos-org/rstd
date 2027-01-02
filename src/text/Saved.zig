//! A buffer as plain data, with its undo history, for a program to write
//! (as ZON, say) and to make the buffer from again, in another run or in
//! other code. It holds no pointer into the buffer's trees: a text is the
//! pieces of the two sources it is made of. Every field has a default, for
//! a form written before the field was there. What is read is checked, as
//! it may be anyone's: a step that would reach outside its text is an
//! error, not a panic later.

const std = @import("std");
const rstd = @import("rstd");
const format = rstd.text.format;
const tree = @import("tree.zig");
const Buffer = rstd.text.Buffer;
const History = rstd.text.History;
const Selection = rstd.text.Selection;
const Snapshot = rstd.text.Snapshot;

const Allocator = std.mem.Allocator;
const Node = tree.Node;

const Saved = @This();

/// `len` bytes from `start` of the text read, or of what was added to it.
pub const Piece = struct { added: bool = false, start: u64 = 0, len: u64 = 0 };

/// `History.Record`.
pub const Record = struct { at: u64 = 0, out: []const Piece = &.{}, in_len: u64 = 0 };

/// `History.Group`, with its records.
pub const Step = struct {
    kind: History.Kind = .other,
    parent: u64 = 0,
    last_child: u64 = 0,
    records: []const Record = &.{},
    before: []const Selection = &.{},
    primary_before: usize = 0,
    after: []const Selection = &.{},
    primary_after: usize = 0,
};

/// The two sources' bytes.
original: []const u8 = "",
added: []const u8 = "",
/// The text's.
pieces: []const Piece = &.{},
steps: []const Step = &.{},
current: u64 = 0,
root_child: u64 = 0,
open: bool = false,
saved_id: u64 = 0,
selections: []const Selection = &.{},
primary: usize = 0,
version: u64 = 0,
encoding: format.Encoding = .utf8,
line_ending: format.LineEnding = .lf,

pub const Error = Allocator.Error || error{
    /// A piece outside its source, a step outside its text, or a history
    /// that is no tree.
    BadSaved,
};

/// `buf` as data, its lists in `arena`; the bytes are `buf`'s own, valid
/// until its next edit.
pub fn take(arena: Allocator, buf: *const Buffer) Allocator.Error!Saved {
    const h = &buf.history;
    const steps = try arena.alloc(Step, h.groups.items.len);
    var start: usize = 0;
    for (h.groups.items, steps) |g, *s| {
        const from = h.records.items[start..g.end];
        const records = try arena.alloc(Record, from.len);
        for (from, records) |r, *to| to.* = .{ .at = r.at, .out = try piecesOf(arena, r.out), .in_len = r.in_len };
        start = g.end;
        s.* = .{
            .kind = g.kind,
            .parent = g.parent,
            .last_child = g.last_child,
            .records = records,
            .before = try arena.dupe(Selection, g.before),
            .primary_before = g.primary_before,
            .after = try arena.dupe(Selection, g.after),
            .primary_after = g.primary_after,
        };
    }
    return .{
        .original = buf.original,
        .added = buf.added.items,
        .pieces = try piecesOf(arena, buf.root),
        .steps = steps,
        .current = h.current,
        .root_child = h.root_child,
        .open = h.open,
        .saved_id = h.saved_id,
        .selections = try arena.dupe(Selection, buf.selections.items),
        .primary = buf.primary,
        .version = buf.version,
        .encoding = buf.format.encoding,
        .line_ending = buf.format.line_ending,
    };
}

/// The pieces of a snapshot, in `arena`.
pub fn takeSnapshot(arena: Allocator, snapshot: *const Snapshot) Allocator.Error![]const Piece {
    const out = try arena.alloc(Piece, snapshot.by_pos.len);
    for (snapshot.by_pos, out) |r, *p| p.* = .{ .added = r.source == .added, .start = r.start, .len = r.len };
    return out;
}

/// The buffer `self` stands for, with copies of all it holds. Selections
/// outside their text are kept to it.
pub fn make(self: *const Saved, gpa: Allocator) Error!Buffer {
    var b = try Buffer.initText(gpa, self.original);
    errdefer b.deinit();
    tree.release(&b.spares, b.root);
    b.root = null;
    try b.added.appendSlice(gpa, self.added);
    const newlines = &b.newlines[@backingInt(tree.Source.added)];
    for (self.added, 0..) |c, i| if (c == '\n') try newlines.append(gpa, i);
    b.root = try treeOf(&b, self.pieces);
    b.version = self.version;
    b.format = .{ .encoding = self.encoding, .line_ending = self.line_ending };
    try self.makeHistory(&b);
    const selections = try selectionsIn(gpa, self.selections, self.primary, b.len());
    b.selections.deinit(gpa);
    b.selections = .fromOwnedSlice(selections.items);
    b.primary = selections.primary;
    return b;
}

/// The snapshot of `buf` that `pieces` stand for.
pub fn makeSnapshot(gpa: Allocator, buf: *const Buffer, pieces: []const Piece) Error!Snapshot {
    for (pieces) |p| _ = try pieceOf(buf, p);
    const runs = try gpa.alloc(Snapshot.Run, pieces.len);
    var pos: u64 = 0;
    for (pieces, runs) |p, *r| {
        r.* = .{ .source = if (p.added) .added else .original, .start = p.start, .len = p.len, .pos = pos };
        pos += p.len;
    }
    return Snapshot.fromRuns(gpa, runs);
}

fn makeHistory(self: *const Saved, b: *Buffer) Error!void {
    const gpa = b.gpa;
    const h = &b.history;
    const n = self.steps.len;
    if (self.current > n or self.saved_id > n) return error.BadSaved;
    if (!self.isChild(self.root_child, 0)) return error.BadSaved;
    for (self.steps, 1..) |s, seq| {
        if (s.parent >= seq or !self.isChild(s.last_child, seq)) return error.BadSaved;
    }
    const lens = try gpa.alloc(u64, n + 1);
    defer gpa.free(lens);
    try self.measure(gpa, b.len(), lens);

    try h.groups.ensureTotalCapacity(gpa, n);
    for (self.steps, 1..) |s, seq| {
        for (s.records) |r| {
            try h.records.ensureUnusedCapacity(gpa, 1);
            h.records.appendAssumeCapacity(.{ .at = r.at, .out = try treeOf(b, r.out), .out_len = lenOf(r.out), .in_len = r.in_len });
        }
        const before = try selectionsIn(gpa, s.before, s.primary_before, lens[@intCast(s.parent)]);
        errdefer gpa.free(before.items);
        const after = try selectionsIn(gpa, s.after, s.primary_after, lens[seq]);
        h.groups.appendAssumeCapacity(.{
            .kind = s.kind,
            .parent = s.parent,
            .last_child = s.last_child,
            .end = h.records.items.len,
            .before = before.items,
            .primary_before = before.primary,
            .after = after.items,
            .primary_after = after.primary,
        });
    }
    h.current = self.current;
    h.root_child = self.root_child;
    h.saved_id = self.saved_id;
    h.open = self.open;
}

/// Whether redo may go to `child` from state `parent`: to none, or to a
/// step made from it.
fn isChild(self: *const Saved, child: u64, parent: u64) bool {
    if (child == 0) return true;
    return child <= self.steps.len and self.steps[@intCast(child - 1)].parent == parent;
}

/// The length of the text at each state, which is `len` at the current
/// one: the steps it was made by are undone, the others made, each record
/// checked to be in the text it is swapped in.
fn measure(self: *const Saved, gpa: Allocator, len: u64, lens: []u64) Error!void {
    const done = try gpa.alloc(bool, lens.len);
    defer gpa.free(done);
    @memset(done, false);
    var seq = self.current;
    lens[@intCast(seq)] = len;
    while (seq != 0) {
        const s = &self.steps[@intCast(seq - 1)];
        var l = lens[@intCast(seq)];
        var i = s.records.len;
        while (i > 0) {
            i -= 1;
            l = try swapped(l, &s.records[i]);
        }
        done[@intCast(seq)] = true;
        lens[@intCast(s.parent)] = l;
        seq = s.parent;
    }
    for (self.steps, 1..) |s, i| {
        if (done[i]) continue;
        var l = lens[@intCast(s.parent)];
        for (s.records) |*r| l = try swapped(l, r);
        lens[i] = l;
    }
}

/// The length of a text of `len` bytes after `r` is swapped in it.
fn swapped(len: u64, r: *const Record) error{BadSaved}!u64 {
    if (r.at > len or r.in_len > len - r.at) return error.BadSaved;
    return len - r.in_len +| lenOf(r.out);
}

fn lenOf(pieces: []const Piece) u64 {
    var n: u64 = 0;
    for (pieces) |p| n +|= p.len;
    return n;
}

const Selections = struct { items: []Selection, primary: usize };

/// `from` in a text of `len` bytes, in `gpa`; at least one.
fn selectionsIn(gpa: Allocator, from: []const Selection, primary: usize, len: u64) Allocator.Error!Selections {
    var list: std.ArrayList(Selection) = .empty;
    errdefer list.deinit(gpa);
    try list.appendSlice(gpa, if (from.len == 0) &.{.{}} else from);
    for (list.items) |*s| {
        s.cursor = @min(s.cursor, len);
        s.mark = @min(s.mark, len);
    }
    const p = Selection.normalize(&list, primary);
    return .{ .items = try list.toOwnedSlice(gpa), .primary = p };
}

fn piecesOf(arena: Allocator, root: ?*Node) Allocator.Error![]const Piece {
    var out: std.ArrayList(Piece) = .empty;
    try collect(arena, &out, root);
    return out.items;
}

fn collect(arena: Allocator, out: *std.ArrayList(Piece), node: ?*Node) Allocator.Error!void {
    const n = node orelse return;
    try collect(arena, out, n.left);
    if (n.piece.len != 0) try out.append(arena, .{ .added = n.piece.source == .added, .start = n.piece.start, .len = n.piece.len });
    try collect(arena, out, n.right);
}

/// A tree of `pieces`, its nodes `b`'s.
fn treeOf(b: *Buffer, pieces: []const Piece) Error!?*Node {
    try b.reserveNodes(pieces.len);
    var root: ?*Node = null;
    for (pieces) |p| {
        if (p.len == 0) continue;
        root = tree.merge(root, b.newNode(try pieceOf(b, p)));
    }
    return root;
}

/// `p` with its newlines, once it is known to be in its source.
fn pieceOf(b: *const Buffer, p: Piece) error{BadSaved}!tree.Piece {
    const source: tree.Source = if (p.added) .added else .original;
    const store = b.stores()[@backingInt(source)];
    if (p.start > store.bytes.len or p.len > store.bytes.len - p.start) return error.BadSaved;
    const first = tree.lowerBound(store.newlines, p.start);
    return .{
        .source = source,
        .start = p.start,
        .len = p.len,
        .lf_first = first,
        .lf_count = tree.lowerBound(store.newlines, p.start + p.len) - first,
    };
}
