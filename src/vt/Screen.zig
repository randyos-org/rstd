//! A terminal's screen: a grid of cells written by a program's output
//! (`feed`), with a cursor, a scrolling region, an alternate screen for
//! full-screen programs and a history of the lines scrolled off the top.
//! A wide character takes two cells, and one of several code points (a
//! letter and its combining marks, an emoji sequence) one cell (`write.zig`).
const std = @import("std");
const cell = @import("cell.zig");
const charset = @import("charset.zig");
const mouse = @import("mouse.zig");
const Parser = @import("Parser.zig");
const History = @import("History.zig");
const dispatch = @import("dispatch.zig");
const write = @import("write.zig");

const Screen = @This();
const Cell = cell.Cell;
const Style = cell.Style;

pub const Cursor = struct {
    row: u16 = 0,
    column: u16 = 0,
    style: Style = .{},
    /// The last column was written: the next character goes on the next line.
    pending_wrap: bool = false,
    origin: bool = false,
    /// G0 and G1, and which of them prints (SI, SO); saved with the cursor.
    charsets: [2]charset.Charset = .{ .ascii, .ascii },
    shifted_out: bool = false,
};

pub const CursorShape = enum { block, underline, bar };

pub const Modes = struct {
    cursor_visible: bool = true,
    /// As the program asks by DECSCUSR (`CSI Ps SP q`); 0 gives these defaults.
    cursor_shape: CursorShape = .block,
    /// By DECSCUSR, or mode 12.
    cursor_blink: bool = false,
    autowrap: bool = true,
    insert: bool = false,
    /// Arrow keys are sent as `ESC O A` rather than `ESC [ A` (DECCKM).
    application_cursor: bool = false,
    bracketed_paste: bool = false,
    focus_events: bool = false,
    /// What of the mouse the program asked to be told (9, 1000, 1002, 1003).
    mouse: mouse.Tracking = .off,
    /// Mouse reports in the SGR encoding (1006).
    mouse_sgr: bool = false,
};

pub const max_title = Parser.max_osc;
pub const max_replies = 256;

gpa: std.mem.Allocator,
columns: u16,
rows: u16,
main: []Cell,
alternate: []Cell,
/// Per row, of the main screen then of the alternate: it wrapped at the
/// right edge into the next.
wraps: []bool,
on_alternate: bool = false,
history: History,
cursor: Cursor = .{},
saved: Cursor = .{},
saved_main: Cursor = .{},
top: u16 = 0,
bottom: u16,
modes: Modes = .{},
parser: Parser = .{},
title_buf: [max_title]u8 = undefined,
title_len: usize = 0,
/// Answers to the program's questions (cursor position, device
/// attributes), for the host to write to its input; `takeReplies` empties it.
reply_buf: [max_replies]u8 = undefined,
reply_len: usize = 0,
/// Set by BEL; the host clears it.
bell: bool = false,
/// Counts the changes, so that a view knows when to draw again.
version: u64 = 0,

/// A screen of `columns` by `rows` (each at least 1) keeping up to
/// `history_limit` lines scrolled off its top.
pub fn init(gpa: std.mem.Allocator, columns: u16, rows: u16, history_limit: usize) std.mem.Allocator.Error!Screen {
    const c = @max(columns, 1);
    const r = @max(rows, 1);
    const main = try gpa.alloc(Cell, @as(usize, c) * r);
    errdefer gpa.free(main);
    const alternate = try gpa.alloc(Cell, @as(usize, c) * r);
    errdefer gpa.free(alternate);
    const wraps = try gpa.alloc(bool, @as(usize, r) * 2);
    errdefer gpa.free(wraps);
    @memset(main, .{});
    @memset(alternate, .{});
    @memset(wraps, false);
    return .{
        .gpa = gpa,
        .columns = c,
        .rows = r,
        .main = main,
        .alternate = alternate,
        .wraps = wraps,
        .history = try History.init(gpa, c, history_limit),
        .bottom = r - 1,
    };
}

pub fn deinit(self: *Screen) void {
    self.gpa.free(self.main);
    self.gpa.free(self.alternate);
    self.gpa.free(self.wraps);
    self.history.deinit(self.gpa);
}

/// Reads a program's output.
pub fn feed(self: *Screen, bytes: []const u8) void {
    self.parser.feed(bytes, self);
    self.version +%= 1;
}

/// Carries out one of the parser's actions (`Parser.feed`'s sink).
pub fn act(self: *Screen, action: Parser.Action) void {
    dispatch.act(self, action);
}

/// The window title the program set.
pub fn title(self: *const Screen) []const u8 {
    return self.title_buf[0..self.title_len];
}

/// The answers to write to the program's input; emptied by the call.
pub fn takeReplies(self: *Screen, out: []u8) []const u8 {
    const n = @min(out.len, self.reply_len);
    @memcpy(out[0..n], self.reply_buf[0..n]);
    std.mem.copyForwards(u8, self.reply_buf[0 .. self.reply_len - n], self.reply_buf[n..self.reply_len]);
    self.reply_len -= n;
    return out[0..n];
}

pub fn reply(self: *Screen, bytes: []const u8) void {
    if (self.reply_len + bytes.len > max_replies) return;
    @memcpy(self.reply_buf[self.reply_len..][0..bytes.len], bytes);
    self.reply_len += bytes.len;
}

pub fn setTitle(self: *Screen, text: []const u8) void {
    self.title_len = @min(text.len, max_title);
    @memcpy(self.title_buf[0..self.title_len], text[0..self.title_len]);
}

/// Row `r` of the screen shown now.
pub fn row(self: *const Screen, r: u16) []const Cell {
    return self.grid()[@as(usize, r) * self.columns ..][0..self.columns];
}

/// The lines of the history and the screen, the oldest first.
pub fn lineCount(self: *const Screen) usize {
    return self.history.count + self.rows;
}

/// Line `i` of the history and the screen; a history line may be
/// narrower or wider than the screen after a resize.
pub fn line(self: *const Screen, i: usize) []const Cell {
    if (i < self.history.count) return self.history.line(i);
    return self.row(@intCast(i - self.history.count));
}

/// Whether line `i` of the history and the screen wrapped at the right
/// edge into the next, so that the two are one line of the program's.
pub fn wrapped(self: *const Screen, i: usize) bool {
    if (i < self.history.count) return self.history.wrapped(i);
    const r = i - self.history.count;
    return r < self.rows and self.gridWraps()[r];
}

fn grid(self: *const Screen) []Cell {
    return if (self.on_alternate) self.alternate else self.main;
}

pub fn gridWraps(self: *const Screen) []bool {
    return if (self.on_alternate) self.wraps[self.rows..] else self.wraps[0..self.rows];
}

pub fn rowMut(self: *Screen, r: u16) []Cell {
    return self.grid()[@as(usize, r) * self.columns ..][0..self.columns];
}

/// What erasing leaves: a blank in the current background (as xterm).
pub fn blank(self: *const Screen) Cell {
    return .{ .style = .{ .bg = self.cursor.style.bg } };
}

pub fn print(self: *Screen, char: u21) void {
    write.print(self, char);
}

pub fn carriageReturn(self: *Screen) void {
    self.cursor.column = 0;
    self.cursor.pending_wrap = false;
}

pub fn backspace(self: *Screen) void {
    if (self.cursor.column > 0) self.cursor.column -= 1;
    self.cursor.pending_wrap = false;
}

/// To the next tab stop, every 8 columns, or the last column.
pub fn tab(self: *Screen, count: u16) void {
    var n = count;
    while (n > 0 and self.cursor.column + 1 < self.columns) : (n -= 1) {
        self.cursor.column = @min((self.cursor.column / 8 + 1) * 8, self.columns - 1);
    }
    self.cursor.pending_wrap = false;
}

pub fn backTab(self: *Screen, count: u16) void {
    var n = count;
    while (n > 0 and self.cursor.column > 0) : (n -= 1) {
        self.cursor.column = (self.cursor.column - 1) / 8 * 8;
    }
    self.cursor.pending_wrap = false;
}

/// Down a line, scrolling the region at its bottom.
pub fn lineFeed(self: *Screen) void {
    self.cursor.pending_wrap = false;
    if (self.cursor.row == self.bottom) {
        self.scrollUp(1);
    } else if (self.cursor.row + 1 < self.rows) {
        self.cursor.row += 1;
    }
}

/// Up a line, scrolling the region at its top.
pub fn reverseIndex(self: *Screen) void {
    self.cursor.pending_wrap = false;
    if (self.cursor.row == self.top) {
        self.scrollDown(1);
    } else if (self.cursor.row > 0) {
        self.cursor.row -= 1;
    }
}

/// Moves the region's lines up `n`, into the history if the region starts
/// at the top of the main screen.
pub fn scrollUp(self: *Screen, n: u16) void {
    const height = self.bottom - self.top + 1;
    const k = @min(n, height);
    if (self.top == 0 and !self.on_alternate) {
        for (0..k) |i| self.history.push(self.row(@intCast(i)), self.gridWraps()[i]);
    }
    self.moveLines(self.top, self.top + k, height - k);
    self.blankLines(self.bottom + 1 - k, k);
}

/// Moves the region's lines down `n`.
pub fn scrollDown(self: *Screen, n: u16) void {
    const height = self.bottom - self.top + 1;
    const k = @min(n, height);
    self.moveLines(self.top + k, self.top, height - k);
    self.blankLines(self.top, k);
}

/// Inserts `n` blank lines at the cursor's, inside the region.
pub fn insertLines(self: *Screen, n: u16) void {
    if (self.cursor.row < self.top or self.cursor.row > self.bottom) return;
    const height = self.bottom - self.cursor.row + 1;
    const k = @min(n, height);
    self.moveLines(self.cursor.row + k, self.cursor.row, height - k);
    self.blankLines(self.cursor.row, k);
    self.cursor.column = 0;
    self.cursor.pending_wrap = false;
}

/// Deletes `n` lines from the cursor's, inside the region.
pub fn deleteLines(self: *Screen, n: u16) void {
    if (self.cursor.row < self.top or self.cursor.row > self.bottom) return;
    const height = self.bottom - self.cursor.row + 1;
    const k = @min(n, height);
    self.moveLines(self.cursor.row, self.cursor.row + k, height - k);
    self.blankLines(self.bottom + 1 - k, k);
    self.cursor.column = 0;
    self.cursor.pending_wrap = false;
}

fn moveLines(self: *Screen, to: u16, from: u16, count: u16) void {
    const g = self.grid();
    const w: usize = self.columns;
    const dst = g[to * w ..][0 .. count * w];
    const src = g[from * w ..][0 .. count * w];
    if (to < from) std.mem.copyForwards(Cell, dst, src) else std.mem.copyBackwards(Cell, dst, src);
    const wraps = self.gridWraps();
    if (to < from) {
        std.mem.copyForwards(bool, wraps[to..][0..count], wraps[from..][0..count]);
    } else {
        std.mem.copyBackwards(bool, wraps[to..][0..count], wraps[from..][0..count]);
    }
}

fn blankLines(self: *Screen, first: u16, count: u16) void {
    const w: usize = self.columns;
    @memset(self.grid()[first * w ..][0 .. count * w], self.blank());
    @memset(self.gridWraps()[first..][0..count], false);
}

/// Inserts `n` blanks at the cursor, moving the rest of the line right.
pub fn insertChars(self: *Screen, n: u16) void {
    const r = self.rowMut(self.cursor.row);
    const at = self.cursor.column;
    const k = @min(n, self.columns - at);
    std.mem.copyBackwards(Cell, r[at + k ..], r[at .. r.len - k]);
    @memset(r[at..][0..k], self.blank());
    write.repair(r);
    self.cursor.pending_wrap = false;
}

/// Deletes `n` characters at the cursor, moving the rest of the line left.
pub fn deleteChars(self: *Screen, n: u16) void {
    const r = self.rowMut(self.cursor.row);
    const at = self.cursor.column;
    const k = @min(n, self.columns - at);
    std.mem.copyForwards(Cell, r[at .. r.len - k], r[at + k ..]);
    @memset(r[r.len - k ..], self.blank());
    write.repair(r);
    self.cursor.pending_wrap = false;
}

/// Blanks `n` characters from the cursor.
pub fn eraseChars(self: *Screen, n: u16) void {
    const r = self.rowMut(self.cursor.row);
    const at = self.cursor.column;
    const k = @min(n, self.columns - at);
    if (k > 0) write.blankHalves(r, at, k);
    @memset(r[at..][0..k], self.blank());
    self.cursor.pending_wrap = false;
}

pub const Erase = enum { after, before, all };

pub fn eraseInLine(self: *Screen, what: Erase) void {
    const r = self.rowMut(self.cursor.row);
    const at = self.cursor.column;
    self.eraseHalves(what);
    const b = self.blank();
    switch (what) {
        .after => @memset(r[at..], b),
        .before => @memset(r[0 .. at + 1], b),
        .all => @memset(r, b),
    }
    // a line cleared to its end no longer runs on
    if (what != .before) self.gridWraps()[self.cursor.row] = false;
    self.cursor.pending_wrap = false;
}

/// Blanks the halves of wide characters that erasing `what` of the
/// cursor's line would cut off.
fn eraseHalves(self: *Screen, what: Erase) void {
    const r = self.rowMut(self.cursor.row);
    const at = self.cursor.column;
    switch (what) {
        .after => write.blankHalves(r, at, r.len - at),
        .before => write.blankHalves(r, 0, @as(usize, at) + 1),
        .all => {},
    }
}

pub fn eraseInDisplay(self: *Screen, what: Erase) void {
    const w: usize = self.columns;
    const at = @as(usize, self.cursor.row) * w + self.cursor.column;
    const g = self.grid();
    const b = self.blank();
    self.eraseHalves(what);
    switch (what) {
        .after => @memset(g[at..], b),
        .before => @memset(g[0 .. at + 1], b),
        .all => @memset(g, b),
    }
    const wraps = self.gridWraps();
    switch (what) {
        .after => @memset(wraps[self.cursor.row..], false),
        .before => @memset(wraps[0..self.cursor.row], false),
        .all => @memset(wraps, false),
    }
    self.cursor.pending_wrap = false;
}

/// To `r`, `c` (0-based; inside the region in origin mode), clamped.
pub fn moveTo(self: *Screen, r: u16, c: u16) void {
    const first: u16 = if (self.cursor.origin) self.top else 0;
    const last: u16 = if (self.cursor.origin) self.bottom else self.rows - 1;
    self.cursor.row = @min(first +| r, last);
    self.cursor.column = @min(c, self.columns - 1);
    self.cursor.pending_wrap = false;
}

/// Up (negative) or down `by` rows, stopping at the region's edges.
pub fn moveRows(self: *Screen, by: i32) void {
    const inside = self.cursor.row >= self.top and self.cursor.row <= self.bottom;
    const first: i32 = if (inside) self.top else 0;
    const last: i32 = if (inside) self.bottom else self.rows - 1;
    self.cursor.row = @intCast(std.math.clamp(@as(i32, self.cursor.row) + by, first, last));
    self.cursor.pending_wrap = false;
}

pub fn moveColumns(self: *Screen, by: i32) void {
    self.cursor.column = @intCast(std.math.clamp(@as(i32, self.cursor.column) + by, 0, @as(i32, self.columns) - 1));
    self.cursor.pending_wrap = false;
}

/// The scrolling region, rows `first` to `last` (0-based); the cursor goes home.
pub fn setRegion(self: *Screen, first: u16, last: u16) void {
    const l = @min(last, self.rows - 1);
    if (first >= l) return;
    self.top = first;
    self.bottom = l;
    self.moveTo(0, 0);
}

pub fn saveCursor(self: *Screen) void {
    self.saved = self.cursor;
}

pub fn restoreCursor(self: *Screen) void {
    self.cursor = self.saved;
    self.cursor.row = @min(self.cursor.row, self.rows - 1);
    self.cursor.column = @min(self.cursor.column, self.columns - 1);
}

/// To the alternate screen, cleared, or back to the main one; `save`
/// keeps the cursor across the switch (mode 1049).
pub fn useAlternate(self: *Screen, on: bool, save: bool) void {
    if (on == self.on_alternate) return;
    if (on) {
        if (save) self.saved_main = self.cursor;
        self.on_alternate = true;
        @memset(self.alternate, .{});
        @memset(self.gridWraps(), false);
    } else {
        self.on_alternate = false;
        if (save) self.cursor = self.saved_main;
    }
    self.cursor.pending_wrap = false;
}

/// Back to the state of a new screen, keeping its size and history.
pub fn reset(self: *Screen) void {
    @memset(self.main, .{});
    @memset(self.alternate, .{});
    @memset(self.wraps, false);
    self.on_alternate = false;
    self.cursor = .{};
    self.saved = .{};
    self.saved_main = .{};
    self.top = 0;
    self.bottom = self.rows - 1;
    self.modes = .{};
    self.title_len = 0;
}

/// A new size (each at least 1). Lines the cursor would leave below the
/// screen go into the history first; the rest is cut or padded.
pub fn resize(self: *Screen, columns: u16, rows: u16) std.mem.Allocator.Error!void {
    const c = @max(columns, 1);
    const r = @max(rows, 1);
    if (c == self.columns and r == self.rows) return;
    const main = try self.gpa.alloc(Cell, @as(usize, c) * r);
    errdefer self.gpa.free(main);
    const alternate = try self.gpa.alloc(Cell, @as(usize, c) * r);
    errdefer self.gpa.free(alternate);
    const wraps = try self.gpa.alloc(bool, @as(usize, r) * 2);
    errdefer self.gpa.free(wraps);
    try self.history.resize(self.gpa, c);
    // the cursor's line stays on the screen
    const drop: u16 = if (self.cursor.row >= r) self.cursor.row - r + 1 else 0;
    if (!self.on_alternate) {
        for (0..drop) |i| self.history.push(self.row(@intCast(i)), self.wraps[i]);
    }
    for (0..r) |i| {
        const to_main = main[i * c ..][0..c];
        const to_alt = alternate[i * c ..][0..c];
        const from = i + drop;
        if (from < self.rows) {
            const at = from * self.columns;
            History.copyLine(to_main, self.main[at..][0..self.columns]);
            History.copyLine(to_alt, self.alternate[at..][0..self.columns]);
            wraps[i] = self.wraps[from];
            wraps[r + i] = self.wraps[self.rows + from];
        } else {
            @memset(to_main, .{});
            @memset(to_alt, .{});
            wraps[i] = false;
            wraps[r + i] = false;
        }
    }
    self.gpa.free(self.main);
    self.gpa.free(self.alternate);
    self.gpa.free(self.wraps);
    self.main = main;
    self.alternate = alternate;
    self.wraps = wraps;
    self.columns = c;
    self.rows = r;
    self.cursor.row -= drop;
    self.cursor.column = @min(self.cursor.column, c - 1);
    self.cursor.pending_wrap = false;
    self.top = 0;
    self.bottom = r - 1;
    self.version +%= 1;
}

test {
    _ = @import("_test/parser.zig");
    _ = @import("_test/screen.zig");
    _ = @import("_test/recorded.zig");
    _ = @import("_test/selection.zig");
    _ = @import("_test/wrap.zig");
    _ = @import("_test/xterm.zig");
    _ = @import("_test/wide.zig");
    _ = @import("_test/width.zig");
}
