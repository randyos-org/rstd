//! A diff of two texts by lines (Myers' algorithm, "An O(ND) Difference
//! Algorithm and Its Variations", 1986), for diffs with no git behind
//! them: the changed regions, grouped into hunks with lines of context as
//! `diff -u` groups them, written in unified form, and a text made from the
//! old one with some of the hunks of the new one taken.
//!
//! A line keeps its line feed, so that a last line without one differs from
//! the same line with one, as in git.

const std = @import("std");

const Allocator = std.mem.Allocator;

/// A run of lines of the old text replaced by a run of the new one; either
/// may be empty. Indices from 0.
pub const Region = struct {
    old: usize,
    old_len: usize,
    new: usize,
    new_len: usize,
};

/// Changed regions with lines of context around them, as a unified diff's
/// `@@` heading counts them, and the regions it holds.
pub const Hunk = struct {
    old: usize,
    old_len: usize,
    new: usize,
    new_len: usize,
    first: usize,
    count: usize,
};

/// Past this many differences in the lines between the common start and
/// end, the lines between are taken as replaced whole.
pub const max_cost = 1024;

/// `text`'s lines, each with its line feed, the last one without one where
/// the text does not end with one; in `arena`.
pub fn split(arena: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    while (start < text.len) {
        const end = if (std.mem.findScalarPos(u8, text, start, '\n')) |i| i + 1 else text.len;
        try out.append(arena, text[start..end]);
        start = end;
    }
    return out.items;
}

/// The regions where `b` differs from `a`, in order, in `arena`.
pub fn regions(arena: Allocator, a: []const []const u8, b: []const []const u8) Allocator.Error![]const Region {
    var head: usize = 0;
    while (head < a.len and head < b.len and std.mem.eql(u8, a[head], b[head])) head += 1;
    var tail: usize = 0;
    while (tail < a.len - head and tail < b.len - head and std.mem.eql(u8, a[a.len - 1 - tail], b[b.len - 1 - tail])) tail += 1;
    const am = a[head .. a.len - tail];
    const bm = b[head .. b.len - tail];
    var out: std.ArrayList(Region) = .empty;
    if (am.len == 0 and bm.len == 0) return out.items;
    if (am.len == 0 or bm.len == 0 or !try middle(arena, am, bm, head, &out)) {
        out.clearRetainingCapacity();
        try out.append(arena, .{ .old = head, .old_len = am.len, .new = head, .new_len = bm.len });
    }
    return out.items;
}

/// Myers' forward search over `a` and `b`, then the path traced back into
/// regions offset by `base`; false where it would cost more than
/// `max_cost`.
fn middle(arena: Allocator, a: []const []const u8, b: []const []const u8, base: usize, out: *std.ArrayList(Region)) Allocator.Error!bool {
    const n: isize = @intCast(a.len);
    const m: isize = @intCast(b.len);
    const max: usize = @min(a.len + b.len, max_cost);
    const off: isize = @intCast(max + 1);
    const v = try arena.alloc(isize, 2 * max + 3);
    @memset(v, 0);
    // each step's `v` for k from -d to d, to trace the path back
    var trace: std.ArrayList([]isize) = .empty;
    var found: ?usize = null;
    var d: usize = 0;
    while (d <= max) : (d += 1) {
        const di: isize = @intCast(d);
        try trace.append(arena, try arena.dupe(isize, v[@intCast(off - di) .. @as(usize, @intCast(off + di)) + 1]));
        var k: isize = -di;
        while (k <= di) : (k += 2) {
            const i: usize = @intCast(off + k);
            var x: isize = if (k == -di or (k != di and v[i - 1] < v[i + 1])) v[i + 1] else v[i - 1] + 1;
            var y = x - k;
            while (x < n and y < m and std.mem.eql(u8, a[@intCast(x)], b[@intCast(y)])) {
                x += 1;
                y += 1;
            }
            v[i] = x;
            if (x >= n and y >= m) {
                found = d;
                break;
            }
        }
        if (found != null) break;
    }
    const cost = found orelse return false;

    // back from the end, one edit a step, joined into regions
    var edits: std.ArrayList(Region) = .empty;
    var x = n;
    var y = m;
    var step = cost;
    while (step > 0) : (step -= 1) {
        const di: isize = @intCast(step);
        const saved = trace.items[step];
        const k = x - y;
        const down = k == -di or (k != di and saved[@intCast(k - 1 + di)] < saved[@intCast(k + 1 + di)]);
        const pk = if (down) k + 1 else k - 1;
        const px = saved[@intCast(pk + di)];
        const py = px - pk;
        x = px + @intFromBool(!down);
        y = py + @intFromBool(down);
        const r: Region = if (down)
            .{ .old = @intCast(x), .old_len = 0, .new = @intCast(py), .new_len = 1 }
        else
            .{ .old = @intCast(px), .old_len = 1, .new = @intCast(y), .new_len = 0 };
        try edits.append(arena, r);
        x = px;
        y = py;
    }
    std.mem.reverse(Region, edits.items);
    for (edits.items) |e| {
        const r: Region = .{ .old = base + e.old, .old_len = e.old_len, .new = base + e.new, .new_len = e.new_len };
        if (out.items.len != 0) {
            const last = &out.items[out.items.len - 1];
            if (last.old + last.old_len == r.old and last.new + last.new_len == r.new) {
                last.old_len += r.old_len;
                last.new_len += r.new_len;
                continue;
            }
        }
        try out.append(arena, r);
    }
    return true;
}

/// `rs` grouped into hunks with `context` lines around them, those whose
/// context would meet joined, as `diff -u` does; in `arena`.
pub fn hunks(arena: Allocator, rs: []const Region, old_lines: usize, new_lines: usize, context: usize) Allocator.Error![]const Hunk {
    var out: std.ArrayList(Hunk) = .empty;
    var i: usize = 0;
    while (i < rs.len) {
        var j = i + 1;
        while (j < rs.len and rs[j].old - (rs[j - 1].old + rs[j - 1].old_len) <= 2 * context) j += 1;
        const first = rs[i];
        const last = rs[j - 1];
        const lead = @min(context, first.old);
        const old_end = @min(old_lines, last.old + last.old_len + context);
        const new_end = @min(new_lines, last.new + last.new_len + context);
        try out.append(arena, .{
            .old = first.old - lead,
            .old_len = old_end - (first.old - lead),
            .new = first.new - lead,
            .new_len = new_end - (first.new - lead),
            .first = i,
            .count = j - i,
        });
        i = j;
    }
    return out.items;
}

/// `b` against `a` as a unified diff's hunks, with `context` lines of
/// context, in `arena`: `@@ -1,2 +1,3 @@` headings and their lines, without
/// the file headers; empty where they are the same.
pub fn unified(arena: Allocator, a: []const u8, b: []const u8, context: usize) Allocator.Error![]const u8 {
    const al = try split(arena, a);
    const bl = try split(arena, b);
    const rs = try regions(arena, al, bl);
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    for (try hunks(arena, rs, al.len, bl.len, context)) |h| {
        write(w, h, rs, al, bl) catch return error.OutOfMemory;
    }
    return out.written();
}

fn write(w: *std.Io.Writer, h: Hunk, rs: []const Region, al: []const []const u8, bl: []const []const u8) std.Io.Writer.Error!void {
    try w.writeAll("@@ -");
    try range(w, h.old, h.old_len);
    try w.writeAll(" +");
    try range(w, h.new, h.new_len);
    try w.writeAll(" @@\n");
    var at = h.old;
    for (rs[h.first .. h.first + h.count]) |r| {
        for (al[at..r.old]) |l| try line(w, ' ', l);
        for (al[r.old .. r.old + r.old_len]) |l| try line(w, '-', l);
        for (bl[r.new .. r.new + r.new_len]) |l| try line(w, '+', l);
        at = r.old + r.old_len;
    }
    for (al[at .. h.old + h.old_len]) |l| try line(w, ' ', l);
}

/// A side's range as `diff -u` writes it: its first line from 1 and its
/// count where that is not 1; an empty side's line is the one before it.
fn range(w: *std.Io.Writer, start: usize, len: usize) std.Io.Writer.Error!void {
    if (len == 1) return w.print("{d}", .{start + 1});
    try w.print("{d},{d}", .{ start + @intFromBool(len != 0), len });
}

fn line(w: *std.Io.Writer, mark: u8, l: []const u8) std.Io.Writer.Error!void {
    try w.writeByte(mark);
    try w.writeAll(l);
    if (l.len == 0 or l[l.len - 1] != '\n') try w.writeAll("\n\\ No newline at end of file\n");
}

/// `a` with the hunks of `b` whose `take` is true put in, the others kept
/// as `a` has them, in `arena`; `take` has one entry per hunk of
/// `hunks(regions(a, b), ...)` with the same `context`.
pub fn apply(arena: Allocator, a: []const u8, b: []const u8, context: usize, take: []const bool) Allocator.Error![]const u8 {
    const al = try split(arena, a);
    const bl = try split(arena, b);
    const rs = try regions(arena, al, bl);
    const hs = try hunks(arena, rs, al.len, bl.len, context);
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    for (hs, 0..) |h, i| {
        if (i >= take.len or !take[i]) continue;
        for (rs[h.first .. h.first + h.count]) |r| {
            for (al[at..r.old]) |l| try out.appendSlice(arena, l);
            for (bl[r.new .. r.new + r.new_len]) |l| try out.appendSlice(arena, l);
            at = r.old + r.old_len;
        }
    }
    for (al[at..]) |l| try out.appendSlice(arena, l);
    return out.items;
}
