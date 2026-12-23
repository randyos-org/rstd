//! A terminal's screen: a grid of cells written by a program's output
//! (`feed`), with a cursor, an alternate screen for full-screen programs and
//! the lines scrolled off the top, kept above it. libghostty-vt reads the
//! output and keeps the screen (`ghostty.zig`); this keeps what a view reads
//! of it after each change: the cursor, the modes, the title, the answers to
//! the program's questions, and the cells of the lines read since.

const std = @import("std");
const ghostty = @import("ghostty.zig");
const cell = @import("cell.zig");
const mouse = @import("mouse.zig");
const read = @import("read.zig");
const Effects = @import("Effects.zig");
const History = @import("History.zig");

const c = ghostty.c;
const Screen = @This();
const Cell = cell.Cell;
const Allocator = std.mem.Allocator;

pub const Cursor = struct {
    row: u16 = 0,
    column: u16 = 0,
    /// The last column was written: the next character goes on the next line.
    pending_wrap: bool = false,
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

pub const max_title = 512;
pub const max_replies = 256;

gpa: Allocator,
columns: u16,
rows: u16,
on_alternate: bool = false,
history: History,
cursor: Cursor = .{},
modes: Modes = .{},
/// Set by BEL; the host clears it.
bell: bool = false,
/// Counts the changes, so that a view knows when to draw again.
version: u64 = 0,
terminal: c.GhosttyTerminal,
render: c.GhosttyRenderState,
effects: *Effects,
/// The last row of the main screen at the last change, which tells how
/// many lines output pushed into the history (`count`).
anchor: c.GhosttyTrackedGridRef = null,
/// Its line, counted from the top of the lines the terminal keeps.
anchor_y: u32 = 0,
/// Set while a resize is read, whose lines into the history are counted
/// by the history's growth alone.
resized: bool = false,
/// The lines the terminal keeps above the screen in use, `history.count`
/// of them the newest.
kept: usize = 0,
title_buf: [max_title]u8 = undefined,
title_len: usize = 0,

/// A screen of `columns` by `rows` (each at least 1) keeping up to
/// `history_limit` lines scrolled off its top. Panics if libghostty-vt
/// refuses arguments it documents as good (a broken invariant).
pub fn init(gpa: Allocator, columns: u16, rows: u16, history_limit: usize) Allocator.Error!Screen {
    ghostty.require();
    const cols = @max(columns, 1);
    const r = @max(rows, 1);
    const effects = try Effects.create(gpa);
    errdefer effects.destroy();
    var t: c.GhosttyTerminal = null;
    try must(c.ghostty_terminal_new(&effects.lib_gpa, &t, cols, r));
    errdefer c.ghostty_terminal_free(t);
    try orOom(effects.attach(t));
    var limit: usize = history_limit;
    try must(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &limit));
    // the pseudo console keeps no history of its own, so a taller screen
    // pulls no lines back from it (`GHOSTTY_TERMINAL_OPT_RESIZE_PULL_SCROLLBACK`)
    var pull = false;
    try must(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_RESIZE_PULL_SCROLLBACK, &pull));
    var blink = false;
    try must(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, &blink));
    // a character of several code points is one cell or two (mode 2027)
    var clusters: c.GhosttyTerminalModeConfig = .{ .mode = c.ghostty_mode_new(2027, false), .value = true };
    try must(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &clusters));
    var render: c.GhosttyRenderState = null;
    try must(c.ghostty_render_state_new(&effects.lib_gpa, &render));
    errdefer c.ghostty_render_state_free(render);
    var s: Screen = .{
        .gpa = gpa,
        .columns = cols,
        .rows = r,
        .history = .{ .limit = history_limit },
        .terminal = t,
        .render = render,
        .effects = effects,
    };
    try s.track();
    s.sync();
    return s;
}

pub fn deinit(self: *Screen) void {
    c.ghostty_tracked_grid_ref_free(self.anchor);
    c.ghostty_render_state_free(self.render);
    c.ghostty_terminal_free(self.terminal);
    self.effects.destroy();
}

/// Reads a program's output.
pub fn feed(self: *Screen, bytes: []const u8) void {
    c.ghostty_terminal_vt_write(self.terminal, bytes.ptr, bytes.len);
    self.changed();
}

/// The window title the program set.
pub fn title(self: *const Screen) []const u8 {
    return self.title_buf[0..self.title_len];
}

/// The answers to write to the program's input; emptied by the call.
pub fn takeReplies(self: *Screen, out: []u8) []const u8 {
    const r = &self.effects.replies;
    const n = @min(out.len, r.items.len);
    @memcpy(out[0..n], r.items[0..n]);
    r.replaceRangeAssumeCapacity(0, n, &.{});
    return out[0..n];
}

/// Row `r` of the screen shown now.
pub fn row(self: *const Screen, r: u16) []const Cell {
    return self.line(self.history.count + r);
}

/// The lines of the history and the screen, the oldest first.
pub fn lineCount(self: *const Screen) usize {
    return self.history.count + self.rows;
}

/// Line `i` of the history and the screen, valid until the screen
/// changes; empty past the last line, or if its cells cannot be had.
pub fn line(self: *const Screen, i: usize) []const Cell {
    if (i >= self.lineCount()) return &.{};
    const e = self.effects;
    if (e.lines_version != self.version) {
        e.dropLines();
        e.lines_version = self.version;
    }
    while (e.lines.items.len <= i) e.lines.append(e.gpa, null) catch return &.{};
    if (e.lines.items[i]) |cells| return cells;
    const cells = e.gpa.alloc(Cell, self.columns) catch return &.{};
    read.line(self.terminal, self.screenY(i), cells);
    e.lines.items[i] = cells;
    return cells;
}

/// Whether line `i` of the history and the screen wrapped at the right
/// edge into the next, so that the two are one line of the program's.
pub fn wrapped(self: *const Screen, i: usize) bool {
    if (i >= self.lineCount()) return false;
    return read.wrapped(self.terminal, self.screenY(i));
}

/// Line `i`'s line among those the terminal keeps, which may be more than
/// the history shows.
fn screenY(self: *const Screen, i: usize) u32 {
    return @intCast(self.kept - self.history.count + i);
}

/// Back to the state of a new screen, keeping its size; the history goes.
pub fn reset(self: *Screen) void {
    c.ghostty_terminal_reset(self.terminal);
    self.changed();
}

/// A new size (each at least 1). The main screen's lines wrap again at
/// the new width; lines the cursor would leave below the screen go into
/// the history.
pub fn resize(self: *Screen, columns: u16, rows: u16) Allocator.Error!void {
    const cols = @max(columns, 1);
    const r = @max(rows, 1);
    if (cols == self.columns and r == self.rows) return;
    try must(c.ghostty_terminal_resize(self.terminal, cols, r, 1, 1));
    self.columns = cols;
    self.rows = r;
    // lines wrapped again move the anchor without any going into the history
    self.resized = true;
    defer self.resized = false;
    self.changed();
}

fn changed(self: *Screen) void {
    self.version +%= 1;
    self.sync();
}

/// Reads what the view needs from the terminal after a change.
fn sync(self: *Screen) void {
    const t = self.terminal;
    const e = self.effects;
    var screen: c.GhosttyTerminalScreen = c.GHOSTTY_TERMINAL_SCREEN_PRIMARY;
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen);
    self.on_alternate = screen == c.GHOSTTY_TERMINAL_SCREEN_ALTERNATE;
    var kept: usize = 0;
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &kept);
    if (!self.on_alternate) self.count(kept);
    self.kept = kept;
    self.history.count = @min(kept, self.history.limit);
    var x: u16 = 0;
    var y: u16 = 0;
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_CURSOR_X, &x);
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y);
    self.cursor.column = x;
    self.cursor.row = y;
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP, &self.cursor.pending_wrap);
    self.syncModes();
    if (e.title_changed) {
        e.title_changed = false;
        var s: c.GhosttyString = .{};
        _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_TITLE, &s);
        self.title_len = @min(s.len, max_title);
        if (self.title_len > 0) @memcpy(self.title_buf[0..self.title_len], s.ptr[0..self.title_len]);
    }
    if (e.bell) {
        e.bell = false;
        self.bell = true;
    }
}

/// The lines output pushed into the main screen's history since the last
/// change, from where its last row (`anchor`) went: lines dropped from the
/// top of what the terminal keeps move it up.
fn count(self: *Screen, kept: usize) void {
    var p: c.GhosttyPointCoordinate = .{};
    const before = self.kept;
    const pushed: usize = if (self.resized)
        kept -| before
    else if (c.ghostty_tracked_grid_ref_point(self.anchor, c.GHOSTTY_POINT_TAG_SCREEN, &p) == c.GHOSTTY_SUCCESS)
        (kept + (self.anchor_y -| p.y)) -| before
    else
        kept;
    self.history.total +%= pushed;
    self.kept = kept;
    self.track() catch {};
}

/// Puts `anchor` on the main screen's last row.
fn track(self: *Screen) Allocator.Error!void {
    if (self.on_alternate) return;
    const y: u32 = @intCast(self.kept + self.rows - 1);
    const p: c.GhosttyPoint = .{ .tag = c.GHOSTTY_POINT_TAG_SCREEN, .value = .{ .coordinate = .{ .x = 0, .y = y } } };
    if (self.anchor == null) {
        try must(c.ghostty_terminal_grid_ref_track(self.terminal, p, &self.anchor));
    } else {
        try must(c.ghostty_tracked_grid_ref_set(self.anchor, self.terminal, p));
    }
    self.anchor_y = y;
}

fn syncModes(self: *Screen) void {
    const t = self.terminal;
    const m = &self.modes;
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_CURSOR_VISIBLE, &m.cursor_visible);
    m.autowrap = mode(t, 7, false);
    m.insert = mode(t, 4, true);
    m.application_cursor = mode(t, 1, false);
    m.bracketed_paste = mode(t, 2004, false);
    m.focus_events = mode(t, 1004, false);
    m.mouse_sgr = mode(t, 1006, false);
    m.mouse = if (mode(t, 1003, false)) .any else if (mode(t, 1002, false)) .button else if (mode(t, 1000, false)) .normal else if (mode(t, 9, false)) .x10 else .off;
    // the cursor's look, as the render state resolves it
    if (c.ghostty_render_state_update(self.render, t) != c.GHOSTTY_SUCCESS) return;
    var style: c.GhosttyCursorStyle = c.GHOSTTY_CURSOR_STYLE_BLOCK;
    _ = c.ghostty_render_state_get(self.render, c.GHOSTTY_RENDER_STATE_DATA_CURSOR_VISUAL_STYLE, &style);
    m.cursor_shape = switch (style) {
        c.GHOSTTY_CURSOR_STYLE_BAR => .bar,
        c.GHOSTTY_CURSOR_STYLE_UNDERLINE => .underline,
        else => .block,
    };
    _ = c.ghostty_render_state_get(self.render, c.GHOSTTY_RENDER_STATE_DATA_CURSOR_BLINKING, &m.cursor_blink);
}

/// Whether mode `n` (ANSI's if `ansi`, else DEC's) is set.
fn mode(t: c.GhosttyTerminal, n: u16, ansi: bool) bool {
    var q: c.GhosttyTerminalModeConfig = .{ .mode = c.ghostty_mode_new(n, ansi) };
    if (c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_MODE, &q) != c.GHOSTTY_SUCCESS) return false;
    return q.value;
}

/// A call whose only failure on good arguments is memory.
fn must(r: c.GhosttyResult) Allocator.Error!void {
    return orOom(ghostty.check(r));
}

fn orOom(r: ghostty.Error!void) Allocator.Error!void {
    r catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unexpected => @panic("libghostty-vt refused a documented argument"),
    };
}

test {
    if (ghostty.available) {
        _ = @import("_test/screen.zig");
        _ = @import("_test/stream.zig");
        _ = @import("_test/recorded.zig");
        _ = @import("_test/selection.zig");
        _ = @import("_test/wrap.zig");
        _ = @import("_test/xterm.zig");
        _ = @import("_test/wide.zig");
        _ = @import("_test/width.zig");
    }
}
