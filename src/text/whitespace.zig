//! The whitespace of a text: the indentation its lines use, told from
//! the lines themselves; spaces and tabs at the ends of lines taken out;
//! and every line ending made one kind. Each edit is one step of the
//! buffer's history.

const std = @import("std");
const rstd = @import("rstd");
const Buffer = rstd.text.Buffer;
const edit_mod = @import("edit.zig");
const format = rstd.text.format;
const Range = rstd.text.Range;

const Allocator = std.mem.Allocator;
const EditError = edit_mod.EditError;
const Replacement = edit_mod.Replacement;

/// One level of indentation: a tab, or `width` spaces.
pub const Indent = struct {
    tabs: bool = false,
    width: u8 = 4,

    const spaces = "        ";

    /// The text of one level; `width` is at most 8.
    pub fn unit(self: Indent) []const u8 {
        return if (self.tabs) "\t" else spaces[0..@min(self.width, spaces.len)];
    }
};

/// The widths of spaces a level may be.
pub const widths = [_]u8{ 2, 3, 4, 8 };

/// The lines looked at to tell the indentation.
pub const lines_looked_at = 10_000;

/// The indentation most of the first lines of `buf` use: tabs when more
/// lines begin with a tab than with spaces, else the width most often
/// added from one indented line to the next; null when no line tells.
pub fn detectIndent(buf: *const Buffer) ?Indent {
    var tab_lines: u64 = 0;
    var space_lines: u64 = 0;
    var counts: [widths.len]u64 = @splat(0);
    var prev: u64 = 0;
    const n = @min(buf.lineCount(), lines_looked_at);
    for (0..n) |row| {
        const line = buf.lineRange(row);
        if (line.len() == 0) continue;
        const first = buf.byteAt(line.min);
        if (first == '\t') {
            tab_lines += 1;
            continue;
        }
        var o = line.min;
        while (o < line.max and buf.byteAt(o) == ' ') o += 1;
        // a blank line, or one of a block comment's lines, tells nothing
        if (o == line.max or buf.byteAt(o) == '*') continue;
        const indent = o - line.min;
        if (indent != 0) space_lines += 1;
        if (indent > prev) for (widths, &counts) |w, *c| {
            if (indent - prev == w) c.* += 1;
        };
        prev = indent;
    }
    if (tab_lines > space_lines) return .{ .tabs = true };
    var best: ?usize = null;
    for (counts, 0..) |c, i| if (c != 0 and (best == null or c > counts[best orelse i])) {
        best = i;
    };
    return .{ .width = widths[best orelse return null] };
}

/// Takes out the spaces and tabs at the end of each line; the count of
/// lines that had some.
pub fn trimTrailing(gpa: Allocator, buf: *Buffer) EditError!usize {
    var reps: std.ArrayList(Replacement) = .empty;
    defer reps.deinit(gpa);
    for (0..@intCast(buf.lineCount())) |row| {
        const line = buf.lineRange(row);
        var o = line.max;
        while (o > line.min and (buf.byteAt(o - 1) == ' ' or buf.byteAt(o - 1) == '\t')) o -= 1;
        if (o < line.max) try reps.append(gpa, .{ .range = .{ .min = o, .max = line.max }, .text = "" });
    }
    if (reps.items.len == 0) return 0;
    buf.closeStep();
    try buf.edit(reps.items, null, buf.primary, .other);
    return reps.items.len;
}

/// Makes every line ending `ending`, and the ending of new lines; false
/// when they all were.
pub fn convertLineEndings(gpa: Allocator, buf: *Buffer, ending: format.LineEnding) EditError!bool {
    buf.format.line_ending = ending;
    var reps: std.ArrayList(Replacement) = .empty;
    defer reps.deinit(gpa);
    const want = ending.bytes();
    const lines = buf.lineCount();
    for (0..@intCast(lines -| 1)) |row| {
        const r: Range = .{ .min = buf.lineRange(row).max, .max = buf.lineStart(row + 1) };
        // the line's ending is `\r\n` or `\n`
        const crlf = r.len() == 2;
        if (crlf == (ending == .crlf)) continue;
        try reps.append(gpa, .{ .range = r, .text = want });
    }
    if (reps.items.len == 0) return false;
    buf.closeStep();
    try buf.edit(reps.items, null, buf.primary, .other);
    return true;
}
