//! Editing a buffer: replacements made as one step of its history, and
//! undoing and making steps again. Each reserves what it needs before it
//! changes anything, so that an allocation that fails leaves the buffer as
//! it was.

const std = @import("std");
const tree = @import("tree.zig");
const Buffer = @import("Buffer.zig");
const History = @import("History.zig");
const Range = @import("Range.zig");
const Selection = @import("Selection.zig");

const Allocator = std.mem.Allocator;
const Node = tree.Node;

pub const Replacement = struct { range: Range, text: []const u8 };

pub const EditError = Allocator.Error || error{ RangeOutsideText, RangesOverlap };

/// Makes `buf`'s spares at least `n`.
pub fn reserveNodes(buf: *Buffer, n: usize) Allocator.Error!void {
    while (buf.spares.count < n) buf.spares.push(try buf.nodes.create(buf.gpa));
}

/// Replaces each range of `reps` (in order, none overlapping, in the text
/// as it is) by its text, as one step of the history, or as part of the
/// open step when it is of the same `kind` (not `other`). The selections
/// become `after` (at least one; `primary` indexes it), in the text as it
/// will be; null moves them with the text, a selection inside a range
/// going to its start.
pub fn edit(buf: *Buffer, reps: []const Replacement, after: ?[]const Selection, primary: usize, kind: History.Kind) EditError!void {
    const gpa = buf.gpa;
    const h = &buf.history;
    var prev_end: u64 = 0;
    var added: usize = 0;
    var added_lf: usize = 0;
    for (reps) |r| {
        if (r.range.min > r.range.max or r.range.max > buf.len()) return error.RangeOutsideText;
        if (r.range.min < prev_end) return error.RangesOverlap;
        prev_end = r.range.max;
        added += r.text.len;
        added_lf += std.mem.countScalar(u8, r.text, '\n');
    }
    if (after) |a| std.debug.assert(a.len != 0);

    // reserve everything first
    const join = h.open and kind != .other and h.undone == 0 and h.groups.items.len != 0 and
        h.groups.items[h.groups.items.len - 1].kind == kind;
    try reserveNodes(buf, 3 * reps.len);
    try buf.added.ensureUnusedCapacity(gpa, added);
    try buf.newlines[@backingInt(tree.Source.added)].ensureUnusedCapacity(gpa, added_lf);
    try h.records.ensureUnusedCapacity(gpa, reps.len);
    if (!join) try h.groups.ensureUnusedCapacity(gpa, 1);
    if (buf.track_changes) try buf.changes.ensureUnusedCapacity(gpa, reps.len);
    const before: []Selection = try gpa.dupe(Selection, if (join) &.{} else buf.selections.items);
    errdefer gpa.free(before);
    // the selections after, kept to the new text and merged
    var new_sels: std.ArrayList(Selection) = .empty;
    defer new_sels.deinit(gpa);
    try new_sels.appendSlice(gpa, after orelse buf.selections.items);
    var new_len = buf.len();
    var i = reps.len;
    while (i > 0) {
        i -= 1;
        const r = reps[i];
        new_len = new_len - r.range.len() + r.text.len;
        if (after == null) for (new_sels.items) |*s| {
            s.cursor = Selection.mapOffset(s.cursor, r.range.min, r.range.max, r.text.len);
            s.mark = Selection.mapOffset(s.mark, r.range.min, r.range.max, r.text.len);
        };
    }
    for (new_sels.items) |*s| {
        s.cursor = @min(s.cursor, new_len);
        s.mark = @min(s.mark, new_len);
    }
    const new_primary = Selection.normalize(&new_sels, if (after != null) primary else buf.primary);
    const after_copy = try gpa.dupe(Selection, new_sels.items);
    errdefer gpa.free(after_copy);
    try buf.selections.ensureTotalCapacity(gpa, new_sels.items.len);

    // from here nothing fails
    h.dropUndone(gpa, &buf.spares);
    if (!join) h.groups.appendAssumeCapacity(.{ .id = h.next_id, .kind = kind, .end = h.records.items.len, .before = before, .primary_before = buf.primary });
    if (!join) h.next_id += 1;
    i = reps.len;
    while (i > 0) {
        i -= 1;
        const r = reps[i];
        const in = addText(buf, r.text);
        const out = swap(buf, r.range.min, r.range.len(), in);
        h.records.appendAssumeCapacity(.{ .at = r.range.min, .out = out, .out_len = r.range.len(), .in_len = r.text.len });
    }
    const g = &h.groups.items[h.groups.items.len - 1];
    g.end = h.records.items.len;
    setSelectionsAssumeCapacity(buf, new_sels.items, new_primary);
    gpa.free(g.after);
    g.after = after_copy;
    g.primary_after = new_primary;
    h.open = kind != .other;
    buf.version += 1;
}

/// Replaces `r` by `text` as a step of its own; the selections move with
/// the text.
pub fn replace(buf: *Buffer, r: Range, text: []const u8) EditError!void {
    buf.closeStep();
    try edit(buf, &.{.{ .range = r, .text = text }}, null, buf.primary, .other);
}

/// Undoes the last step done; false when there is none.
pub fn undo(buf: *Buffer) Allocator.Error!bool {
    const h = &buf.history;
    if (h.done() == 0) return false;
    const gi = h.done() - 1;
    const g = h.groups.items[gi];
    const start = h.recordStart(gi);
    try reserveSwaps(buf, g.end - start, g.before.len);
    var i = g.end;
    while (i > start) {
        i -= 1;
        swapRecord(buf, &h.records.items[i]);
    }
    setSelectionsAssumeCapacity(buf, g.before, g.primary_before);
    h.undone += 1;
    h.open = false;
    buf.version += 1;
    return true;
}

/// Makes the first step undone again; false when there is none.
pub fn redo(buf: *Buffer) Allocator.Error!bool {
    const h = &buf.history;
    if (h.undone == 0) return false;
    const gi = h.done();
    const g = h.groups.items[gi];
    const start = h.recordStart(gi);
    try reserveSwaps(buf, g.end - start, g.after.len);
    for (h.records.items[start..g.end]) |*r| swapRecord(buf, r);
    setSelectionsAssumeCapacity(buf, g.after, g.primary_after);
    h.undone -= 1;
    h.open = false;
    buf.version += 1;
    return true;
}

fn reserveSwaps(buf: *Buffer, records: usize, sels: usize) Allocator.Error!void {
    try reserveNodes(buf, 2 * records);
    if (buf.track_changes) try buf.changes.ensureUnusedCapacity(buf.gpa, records);
    try buf.selections.ensureTotalCapacity(buf.gpa, sels);
}

fn setSelectionsAssumeCapacity(buf: *Buffer, sels: []const Selection, primary: usize) void {
    buf.selections.clearRetainingCapacity();
    buf.selections.appendSliceAssumeCapacity(sels);
    buf.primary = primary;
}

/// Puts the text a record took out back, and takes out what it put in.
fn swapRecord(buf: *Buffer, r: *History.Record) void {
    const out = swap(buf, r.at, r.in_len, r.out);
    r.out = out;
    const l = r.in_len;
    r.in_len = r.out_len;
    r.out_len = l;
}

/// Appends `text` to the added source, as a node; null for no text.
fn addText(buf: *Buffer, text: []const u8) ?*Node {
    if (text.len == 0) return null;
    const start = buf.added.items.len;
    buf.added.appendSliceAssumeCapacity(text);
    const nl = &buf.newlines[@backingInt(tree.Source.added)];
    const lf_first = nl.items.len;
    for (text, 0..) |c, j| if (c == '\n') nl.appendAssumeCapacity(start + j);
    return buf.newNode(.{ .source = .added, .start = start, .len = text.len, .lf_first = lf_first, .lf_count = nl.items.len - lf_first });
}

/// Takes `n` bytes at `at` out of the tree and puts `in` there; returns
/// what it took out. Needs two spares.
fn swap(buf: *Buffer, at: u64, n: u64, in: ?*Node) ?*Node {
    const start_point = buf.pointOf(at);
    const old_end_point = buf.pointOf(at + n);
    const s = buf.stores();
    const a = tree.split(&s, &buf.spares, buf.root, at);
    const b = tree.split(&s, &buf.spares, a.right, n);
    const in_len = tree.len(in);
    buf.root = tree.merge(tree.merge(a.left, in), b.right);
    if (buf.track_changes) buf.changes.appendAssumeCapacity(.{
        .start = at,
        .old_end = at + n,
        .new_end = at + in_len,
        .start_point = start_point,
        .old_end_point = old_end_point,
        .new_end_point = buf.pointOf(at + in_len),
    });
    return b.left;
}
