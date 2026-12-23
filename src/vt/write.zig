//! A character written to a screen's cells: a wide one takes two (the
//! second a `.right` that holds nothing) and wraps whole to the next line,
//! one that joins the character left of the cursor (a combining mark, a
//! variation selector, the rest of an emoji sequence) goes into its cell,
//! and a character written over half of a wide one blanks the other half,
//! as Windows Terminal writes them (`ROW::WriteHelper` in
//! `src/buffer/out/Row.cpp`, commit 852689ef of microsoft/terminal; MIT,
//! Copyright (c) Microsoft Corporation).
const std = @import("std");
const cell = @import("cell.zig");
const charset = @import("charset.zig");
const width = @import("unicode/width.zig");
const Screen = @import("Screen.zig");

const Cell = cell.Cell;

pub fn print(s: *Screen, char: u21) void {
    const set = s.cursor.charsets[@intFromBool(s.cursor.shifted_out)];
    const c = charset.map(set, char);
    // ASCII joins nothing, as Windows Terminal's fast path has it
    if (c >= 0x80 and joinLeft(s, c)) return;
    var w: u16 = if (c < 0x80) 1 else width.Cluster.start(c).width();
    if (w > s.columns) w = 1;
    if (s.cursor.pending_wrap and s.modes.autowrap) wrap(s);
    if (w == 2 and s.cursor.column + 1 == s.columns) {
        if (s.modes.autowrap) {
            // the last column stays blank and the character goes on the next line
            const r = s.rowMut(s.cursor.row);
            blankHalves(r, r.len - 1, 1);
            var pad = s.blank();
            pad.part = .pad;
            r[r.len - 1] = pad;
            wrap(s);
        } else s.cursor.column -= 1;
    }
    const r = s.rowMut(s.cursor.row);
    const at = s.cursor.column;
    if (s.modes.insert) @memmove(r[at + w ..], r[at .. r.len - w]);
    blankHalves(r, at, w);
    r[at] = .{ .char = c, .style = s.cursor.style, .part = if (w == 2) .left else .whole };
    if (w == 2) r[at + 1] = .{ .style = s.cursor.style, .part = .right };
    // a wide character pushed off the end
    if (s.modes.insert) repair(r);
    advance(s, at + w);
}

/// To the start of the next line, the one left running on into it.
fn wrap(s: *Screen) void {
    s.gridWraps()[s.cursor.row] = true;
    s.cursor.column = 0;
    s.lineFeed();
}

/// The cursor to column `to`, or on the last with the next character wrapping.
fn advance(s: *Screen, to: usize) void {
    if (to < s.columns) {
        s.cursor.column = @intCast(to);
        s.cursor.pending_wrap = false;
    } else {
        s.cursor.column = s.columns - 1;
        s.cursor.pending_wrap = s.modes.autowrap;
    }
}

/// Joins `c` to the character left of the cursor if it is the rest of it;
/// a character it makes wide (U+FE0F after an emoji) takes the next cell
/// too, if the line has it.
fn joinLeft(s: *Screen, c: u21) bool {
    var at: usize = if (s.cursor.pending_wrap) s.cursor.column else if (s.cursor.column > 0) s.cursor.column - 1 else return false;
    const r = s.rowMut(s.cursor.row);
    if (r[at].part == .right and at > 0) at -= 1;
    const base = &r[at];
    if (base.part == .right or base.part == .pad) return false;
    const before = base.joined();
    var cl = width.Cluster.of(base.char, before);
    if (!cl.join(c)) return false;
    if (before.len < cell.max_marks) base.marks[before.len] = c;
    if (cl.width() == 2 and base.part == .whole and at + 1 < r.len) {
        blankHalves(r, at + 1, 1);
        base.part = .left;
        r[at + 1] = .{ .style = base.style, .part = .right };
        advance(s, at + 2);
    }
    return true;
}

/// Blanks the halves of wide characters that writing `n` cells at `at`
/// would leave without their other half.
pub fn blankHalves(r: []Cell, at: usize, n: usize) void {
    if (r[at].part == .right and at > 0) halfBlank(&r[at - 1]);
    const last = at + n - 1;
    if (r[last].part == .left and last + 1 < r.len) halfBlank(&r[last + 1]);
}

/// Blanks every half of a wide character whose other half is gone, after
/// cells were moved or cut.
pub fn repair(r: []Cell) void {
    for (r, 0..) |*c, i| switch (c.part) {
        .left => if (i + 1 == r.len or r[i + 1].part != .right) halfBlank(c),
        .right => if (i == 0 or r[i - 1].part != .left) halfBlank(c),
        .whole, .pad => {},
    };
}

fn halfBlank(c: *Cell) void {
    c.* = .{ .style = c.style };
}
