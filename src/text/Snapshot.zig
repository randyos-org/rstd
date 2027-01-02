//! The pieces of a buffer's text at a moment (when it was saved, or as it
//! was made), to tell which lines differ from it now: a byte is the same
//! byte while it is the same place in the same source, as the sources only
//! grow, so that the lines are compared without reading the whole text.
//! Only the lines asked about are looked at. A place in it can be followed
//! to where it is in a later snapshot of the same buffer.

const std = @import("std");
const rstd = @import("rstd");
const tree = @import("tree.zig");
const Buffer = rstd.text.Buffer;

const Allocator = std.mem.Allocator;
const Source = tree.Source;

const Snapshot = @This();

/// A piece: `len` bytes of `source` from `start`, at `pos` in the text.
pub const Run = struct { source: Source, start: u64, len: u64, pos: u64 };

/// In the text's order.
by_pos: []Run,
/// The indices of `by_pos` in the order of their sources' places.
by_source: []u32,
len: u64,

/// The pieces of `buf`'s text now.
pub fn take(gpa: Allocator, buf: *const Buffer) Allocator.Error!Snapshot {
    var runs: std.ArrayList(Run) = .empty;
    errdefer runs.deinit(gpa);
    try collect(gpa, &runs, buf.root, 0);
    return fromRuns(gpa, try runs.toOwnedSlice(gpa));
}

/// The text `buf` was made with, before any edit.
pub fn original(gpa: Allocator, buf: *const Buffer) Allocator.Error!Snapshot {
    const runs = try gpa.alloc(Run, if (buf.original.len == 0) 0 else 1);
    if (runs.len != 0) runs[0] = .{ .source = .original, .start = 0, .len = buf.original.len, .pos = 0 };
    return fromRuns(gpa, runs);
}

/// The snapshot of `runs`, in the text's order, which it takes, and frees if it fails.
pub fn fromRuns(gpa: Allocator, runs: []Run) Allocator.Error!Snapshot {
    errdefer gpa.free(runs);
    const order = try gpa.alloc(u32, runs.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, runs, struct {
        fn lt(r: []Run, a: u32, b: u32) bool {
            const x = r[a];
            const y = r[b];
            return @backingInt(x.source) < @backingInt(y.source) or (x.source == y.source and x.start < y.start);
        }
    }.lt);
    var len: u64 = 0;
    for (runs) |r| len += r.len;
    return .{ .by_pos = runs, .by_source = order, .len = len };
}

fn collect(gpa: Allocator, runs: *std.ArrayList(Run), node: ?*tree.Node, base: u64) Allocator.Error!void {
    const n = node orelse return;
    try collect(gpa, runs, n.left, base);
    const at = base + tree.len(n.left);
    if (n.piece.len != 0) try runs.append(gpa, .{ .source = n.piece.source, .start = n.piece.start, .len = n.piece.len, .pos = at });
    try collect(gpa, runs, n.right, at + n.piece.len);
}

/// A copy of its own.
pub fn dupe(self: *const Snapshot, gpa: Allocator) Allocator.Error!Snapshot {
    const by_pos = try gpa.dupe(Run, self.by_pos);
    errdefer gpa.free(by_pos);
    return .{ .by_pos = by_pos, .by_source = try gpa.dupe(u32, self.by_source), .len = self.len };
}

pub fn deinit(self: *Snapshot, gpa: Allocator) void {
    gpa.free(self.by_pos);
    gpa.free(self.by_source);
    self.* = undefined;
}

/// Where a part of the text now was in the snapshot: `len` bytes at
/// `pos`, or not there (`pos` null).
const Cover = struct { pos: ?u64, len: u64 };

/// The snapshot's part from `source`'s byte `at`, up to `end`.
fn cover(self: *const Snapshot, source: Source, at: u64, end: u64) Cover {
    // the first run of `source` that ends after `at`
    var lo: usize = 0;
    var hi: usize = self.by_source.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const r = self.by_pos[self.by_source[mid]];
        if (@backingInt(r.source) < @backingInt(source) or (r.source == source and r.start + r.len <= at)) lo = mid + 1 else hi = mid;
    }
    if (lo == self.by_source.len) return .{ .pos = null, .len = end - at };
    const r = self.by_pos[self.by_source[lo]];
    if (r.source != source) return .{ .pos = null, .len = end - at };
    if (r.start > at) return .{ .pos = null, .len = @min(end, r.start) - at };
    return .{ .pos = r.pos + (at - r.start), .len = @min(end, r.start + r.len) - at };
}

/// Where the snapshot's place `pos` is in `now`, a snapshot of the same
/// buffer: where the first of its bytes from there on that `now` has is,
/// or `now`'s end where it has none of them. So a place whose text was
/// taken out is where it was taken out, and is itself again once an undo
/// brings the text back.
pub fn follow(self: *const Snapshot, now: *const Snapshot, pos: u64) u64 {
    for (self.by_pos[self.runAt(pos)..]) |r| {
        const end = r.start + r.len;
        var at = r.start + (pos -| r.pos);
        while (at < end) {
            const c = now.cover(r.source, at, end);
            if (c.pos) |p| return p;
            at += c.len;
        }
    }
    return now.len;
}

/// The offset of the row and column `p` in the snapshot of `buf`, its
/// column kept to its line, a row past the last being the end.
pub fn offsetOf(self: *const Snapshot, buf: *const Buffer, p: Buffer.Point) u64 {
    const start = if (p.row == 0) 0 else (self.newlineAt(buf, p.row - 1) orelse return self.len) + 1;
    const end = self.newlineAt(buf, p.row) orelse self.len;
    return @min(start +| p.column, end);
}

/// The row of the snapshot's place `pos`, counted from 0.
pub fn rowOf(self: *const Snapshot, buf: *const Buffer, pos: u64) u64 {
    var row: u64 = 0;
    for (self.by_pos) |r| {
        if (r.pos >= pos) break;
        const all = buf.newlines[@backingInt(r.source)].items;
        row += tree.lowerBound(all, r.start + @min(r.len, pos - r.pos)) - tree.lowerBound(all, r.start);
    }
    return row;
}

/// The snapshot's byte at `pos`; null at its end.
pub fn byteAt(self: *const Snapshot, buf: *const Buffer, pos: u64) ?u8 {
    const i = self.runAt(pos);
    if (i == self.by_pos.len) return null;
    const r = self.by_pos[i];
    const bytes = if (r.source == .original) buf.original else buf.added.items;
    return bytes[@intCast(r.start + (pos - r.pos))];
}

/// Where the snapshot's newline `n`, counted from 0, is, if it has so many.
fn newlineAt(self: *const Snapshot, buf: *const Buffer, n: u64) ?u64 {
    var left = n;
    for (self.by_pos) |r| {
        const all = buf.newlines[@backingInt(r.source)].items;
        const first = tree.lowerBound(all, r.start);
        const count = tree.lowerBound(all, r.start + r.len) - first;
        if (left < count) return r.pos + (all[first + @as(usize, @intCast(left))] - r.start);
        left -= count;
    }
    return null;
}

/// The index of the run that holds `pos`; the number of runs at the end.
fn runAt(self: *const Snapshot, pos: u64) usize {
    var lo: usize = 0;
    var hi: usize = self.by_pos.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (self.by_pos[mid].pos + self.by_pos[mid].len <= pos) lo = mid + 1 else hi = mid;
    }
    return lo;
}

/// Whether the snapshot's byte before `pos` ends a line, or `pos` is its
/// start.
fn lineStartsAt(self: *const Snapshot, buf: *const Buffer, pos: u64) bool {
    if (pos == 0) return true;
    return self.byteAt(buf, pos - 1) == '\n';
}

/// How a line differs from the snapshot.
pub const LineState = struct {
    /// It has bytes the snapshot has not, or not in its order.
    changed: bool = false,
    /// Lines of the snapshot were taken out just above it.
    deleted_above: bool = false,
    /// Lines of the snapshot were taken out below it, the last line.
    deleted_below: bool = false,
};

/// Where the bytes of a part of the text are: a byte's place in the
/// snapshot, null when it is not there.
const Walk = struct {
    snap: *const Snapshot,
    buf: *const Buffer,

    /// The snapshot place of the text's byte at `off`.
    fn posOf(self: Walk, off: u64) ?u64 {
        const f = tree.find(self.buf.root, off) orelse return null;
        const p = f.node.piece;
        const at = p.start + (off - f.start);
        return self.snap.cover(p.source, at, at + 1).pos;
    }
};

/// What the bytes of a line are in the snapshot.
const Span = struct { all_in: bool = true, contiguous: bool = true, first: ?u64 = null, last: ?u64 = null };

fn spanOf(self: *const Snapshot, buf: *const Buffer, min: u64, max: u64) Span {
    var out: Span = .{};
    // the snapshot place of the byte before, while it is there
    var prev: ?u64 = null;
    var off = min;
    while (off < max) {
        const f = tree.find(buf.root, off) orelse break;
        const p = f.node.piece;
        const run_end = @min(max, f.start + p.len);
        var at = p.start + (off - f.start);
        while (off < run_end) {
            const c = self.cover(p.source, at, at + (run_end - off));
            if (c.pos) |pos| {
                if (off == min) {
                    out.first = pos;
                } else if (prev) |pv| {
                    if (pos != pv + 1) out.contiguous = false;
                }
                prev = pos + c.len - 1;
            } else {
                out.all_in = false;
                prev = null;
            }
            at += c.len;
            off += c.len;
        }
    }
    out.last = prev;
    return out;
}

/// The states of the rows `first` to `first + out.len - 1` of `buf`, which
/// has at least that many lines.
pub fn lineStates(self: *const Snapshot, buf: *const Buffer, first: u64, out: []LineState) void {
    @memset(out, .{});
    const text_len = buf.len();
    const lines = buf.lineCount();
    const walk: Walk = .{ .snap = self, .buf = buf };
    for (out, 0..) |*st, i| {
        const row = first + i;
        const min = buf.lineStart(row);
        const max = if (row + 1 < lines) buf.lineStart(row + 1) else text_len;
        // the byte before the line, in the snapshot
        const before: ?u64 = if (min == 0) null else walk.posOf(min - 1);
        if (min == max) {
            // an empty last line: was anything after the text's end?
            const end_pos = if (min == 0) @as(?u64, 0) else if (before) |b| b + 1 else null;
            if (end_pos) |e| st.deleted_above = e != self.len;
            continue;
        }
        const s = self.spanOf(buf, min, max);
        const first_pos = s.first orelse {
            st.changed = true;
            continue;
        };
        const starts = self.lineStartsAt(buf, first_pos);
        // the line's last byte, its ending or the text's last
        const ends = max < text_len or (s.last != null and (s.last orelse 0) + 1 == self.len);
        st.changed = !(s.all_in and s.contiguous and starts and ends);
        if (starts) {
            if (min == 0) st.deleted_above = first_pos != 0 else if (before) |b| {
                st.deleted_above = first_pos != b + 1;
            }
        }
        // the last line, whole, with lines after it taken out
        if (max == text_len and s.all_in and s.contiguous and starts and !ends) {
            const next = (s.last orelse 0) + 1;
            if (self.lineStartsAt(buf, next + 1) and next < self.len) {
                st.changed = false;
                st.deleted_below = true;
            }
        }
    }
}
