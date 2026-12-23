//! A text being edited: a piece table whose pieces are kept in a treap
//! with their bytes and newlines (`tree.zig`), so that an offset, a line
//! or an edit costs logarithmic time in the number of pieces; an undo
//! history, a tree of steps that keeps the text taken out as pieces
//! (`History.zig`); several selections; the changes made, as byte and
//! row-and-column ranges, for an incremental parser to follow; and the
//! format of the file it was read from (`format.zig`).
//!
//! The text is UTF-8 with the file's own line endings: a line ends at
//! `\n`, and a `\r` before it belongs to the ending. Offsets are bytes.

const std = @import("std");
const edit_mod = @import("edit.zig");
const file_mod = @import("file.zig");
const format_mod = @import("format.zig");
const tree = @import("tree.zig");
const History = @import("History.zig");
const Range = @import("Range.zig");
const Selection = @import("Selection.zig");

const Allocator = std.mem.Allocator;
const Node = tree.Node;

const Buffer = @This();

/// A place as a 0-based row and a column in bytes from the row's start.
pub const Point = struct { row: u64 = 0, column: u64 = 0 };

/// What an edit did: `start..old_end` became `start..new_end`.
pub const Change = struct {
    start: u64,
    old_end: u64,
    new_end: u64,
    start_point: Point,
    old_end_point: Point,
    new_end_point: Point,
};

gpa: Allocator,
/// The allocation the original text is in, if the buffer owns one.
original_alloc: []u8 = &.{},
original: []const u8 = "",
added: std.ArrayList(u8) = .empty,
/// The offsets of each source's newlines.
newlines: [2]std.ArrayList(u64) = .{ .empty, .empty },
root: ?*Node = null,
spares: tree.Spares = .{},
nodes: std.heap.MemoryPool(Node) = .empty,
random: std.Random.Xoshiro256 = .init(0x7e57),
history: History = .{},
/// Always at least one; sorted, none overlapping.
selections: std.ArrayList(Selection) = .empty,
primary: usize = 0,
/// When set, each edit, undo and redo appends what it did to `changes`;
/// the owner clears them once they are followed.
track_changes: bool = false,
changes: std.ArrayList(Change) = .empty,
/// Counts the edits, undos and redos.
version: u64 = 0,
format: format_mod.Format = .{},

pub const initFile = file_mod.initFile;
pub const write = file_mod.write;
pub const edit = edit_mod.edit;
pub const replace = edit_mod.replace;
pub const undo = edit_mod.undo;
pub const redo = edit_mod.redo;
pub const goTo = edit_mod.goTo;
pub const older = edit_mod.older;
pub const newer = edit_mod.newer;
pub const reserveNodes = edit_mod.reserveNodes;

/// An empty buffer.
pub fn init(gpa: Allocator) Allocator.Error!Buffer {
    var b: Buffer = .{ .gpa = gpa };
    try b.selections.append(gpa, .{});
    return b;
}

/// A buffer of `text`, which it copies.
pub fn initText(gpa: Allocator, text: []const u8) Allocator.Error!Buffer {
    const copy = try gpa.dupe(u8, text);
    errdefer gpa.free(copy);
    return initOwned(gpa, copy, copy);
}

/// A buffer of `text`, a part of `alloc`, an allocation of `gpa` it takes.
pub fn initOwned(gpa: Allocator, alloc: []u8, text: []const u8) Allocator.Error!Buffer {
    var b = try init(gpa);
    errdefer b.deinit();
    b.original_alloc = alloc;
    b.original = text;
    var nl: std.ArrayList(u64) = .empty;
    errdefer nl.deinit(gpa);
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, '\n')) |at| : (i = at + 1) try nl.append(gpa, at);
    b.newlines[@backingInt(tree.Source.original)] = nl;
    if (text.len != 0) {
        try b.reserveNodes(1);
        b.root = b.newNode(.{ .source = .original, .start = 0, .len = text.len, .lf_first = 0, .lf_count = nl.items.len });
    }
    return b;
}

pub fn deinit(self: *Buffer) void {
    const gpa = self.gpa;
    self.history.deinit(gpa, &self.spares);
    self.nodes.deinit(gpa);
    self.added.deinit(gpa);
    for (&self.newlines) |*n| n.deinit(gpa);
    self.selections.deinit(gpa);
    self.changes.deinit(gpa);
    gpa.free(self.original_alloc);
    self.* = undefined;
}

/// The sources' bytes and newlines, valid until the next edit.
pub fn stores(self: *const Buffer) [2]tree.Store {
    return .{
        .{ .bytes = self.original, .newlines = self.newlines[0].items },
        .{ .bytes = self.added.items, .newlines = self.newlines[1].items },
    };
}

/// A node of `piece`, from the spares, which must have one.
pub fn newNode(self: *Buffer, piece: tree.Piece) *Node {
    const n = self.spares.pop();
    n.* = .{ .piece = piece, .priority = self.random.random().int(u32) };
    tree.update(n);
    return n;
}

/// In bytes.
pub fn len(self: *const Buffer) u64 {
    return tree.len(self.root);
}

pub fn lineCount(self: *const Buffer) u64 {
    return tree.lf(self.root) + 1;
}

/// Where line `row` starts; the end of the text past the last line.
pub fn lineStart(self: *const Buffer, row: u64) u64 {
    if (row == 0) return 0;
    if (row >= self.lineCount()) return self.len();
    const s = self.stores();
    return tree.afterNewline(&s, self.root, row - 1);
}

/// Line `row`'s text without its ending.
pub fn lineRange(self: *const Buffer, row: u64) Range {
    const start = self.lineStart(row);
    if (row + 1 >= self.lineCount()) return .{ .min = start, .max = self.len() };
    var end = self.lineStart(row + 1) - 1;
    if (end > start and self.byteAt(end - 1) == '\r') end -= 1;
    return .{ .min = start, .max = end };
}

/// The line `offset` is on.
pub fn lineOf(self: *const Buffer, offset: u64) u64 {
    const s = self.stores();
    return tree.newlinesBefore(&s, self.root, @min(offset, self.len()));
}

pub fn pointOf(self: *const Buffer, offset: u64) Point {
    const o = @min(offset, self.len());
    const row = self.lineOf(o);
    return .{ .row = row, .column = o - self.lineStart(row) };
}

/// The offset of `p`, its column kept to its line's text.
pub fn offsetOf(self: *const Buffer, p: Point) u64 {
    if (p.row >= self.lineCount()) return self.len();
    const r = self.lineRange(p.row);
    return @min(r.min + p.column, r.max);
}

/// The bytes from `offset` to the end of the piece holding it, valid until
/// the next edit; empty at the end.
pub fn chunkAt(self: *const Buffer, offset: u64) []const u8 {
    const f = tree.find(self.root, offset) orelse return "";
    const p = f.node.piece;
    const rel = offset - f.start;
    if (rel >= p.len) return "";
    const bytes = if (p.source == .original) self.original else self.added.items;
    return bytes[@intCast(p.start + rel)..@intCast(p.start + p.len)];
}

/// The byte at `offset`, which is less than the length.
pub fn byteAt(self: *const Buffer, offset: u64) u8 {
    return self.chunkAt(offset)[0];
}

/// Copies the text from `offset` into `dest`, as much as fits; returns
/// how much.
pub fn read(self: *const Buffer, offset: u64, dest: []u8) usize {
    var done: usize = 0;
    while (done < dest.len) {
        const c = self.chunkAt(offset + done);
        if (c.len == 0) break;
        const n = @min(c.len, dest.len - done);
        @memcpy(dest[done..][0..n], c[0..n]);
        done += n;
    }
    return done;
}

/// The text of `r`, clamped to the text, in `gpa`.
pub fn slice(self: *const Buffer, gpa: Allocator, r: Range) Allocator.Error![]u8 {
    const end = @min(r.max, self.len());
    const start = @min(r.min, end);
    const out = try gpa.alloc(u8, @intCast(end - start));
    _ = self.read(start, out);
    return out;
}

/// The offset after the UTF-8 sequence at `offset`; the end stays.
pub fn nextChar(self: *const Buffer, offset: u64) u64 {
    const n = self.len();
    if (offset >= n) return n;
    var o = offset + 1;
    while (o < n and self.byteAt(o) & 0xc0 == 0x80 and o - offset < 4) o += 1;
    return o;
}

/// The offset of the UTF-8 sequence before `offset`; the start stays.
pub fn prevChar(self: *const Buffer, offset: u64) u64 {
    if (offset == 0) return 0;
    var o = @min(offset, self.len()) - 1;
    while (o > 0 and self.byteAt(o) & 0xc0 == 0x80 and offset - o < 4) o -= 1;
    return o;
}

/// Whether the text differs from what was last saved (`markSaved`).
pub fn isModified(self: *const Buffer) bool {
    return self.history.currentId() != self.history.saved_id;
}

/// Marks the text as saved and ends the open step, so that an edit after it
/// is a change.
pub fn markSaved(self: *Buffer) void {
    self.history.open = false;
    self.history.saved_id = self.history.currentId();
}

/// Ends the open step, so that the next edit is a step of its own.
pub fn closeStep(self: *Buffer) void {
    self.history.open = false;
}

pub fn primarySelection(self: *const Buffer) Selection {
    return self.selections.items[@min(self.primary, self.selections.items.len - 1)];
}

/// Sets the selections, at least one, kept to the text; `primary` is an
/// index in `sels`. Ends the open step.
pub fn setSelections(self: *Buffer, sels: []const Selection, primary: usize) Allocator.Error!void {
    std.debug.assert(sels.len != 0);
    try self.selections.ensureTotalCapacity(self.gpa, sels.len);
    self.selections.clearRetainingCapacity();
    const n = self.len();
    for (sels) |s| self.selections.appendAssumeCapacity(.{ .cursor = @min(s.cursor, n), .mark = @min(s.mark, n), .goal = s.goal });
    self.primary = Selection.normalize(&self.selections, primary);
    self.closeStep();
}
