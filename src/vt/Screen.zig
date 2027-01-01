//! A terminal's screen: a grid of cells written by a program's output
//! (`feed`), with a cursor, an alternate screen for full-screen programs and
//! the lines scrolled off the top, kept above it. libghostty-vt reads the
//! output and keeps the screen (`ghostty.zig`); this keeps what a view reads
//! of it after each change: the cursor, the modes, the title, the answers to
//! the program's questions, and the cells of the lines read, which a change
//! reads again only where libghostty-vt says rows changed (`Lines.zig`).

const std = @import("std");
const ghostty = @import("ghostty.zig");
const cell = @import("cell.zig");
const keys = @import("keys.zig");
const mouse = @import("mouse.zig");
const read = @import("read.zig");
const replay = @import("replay.zig");
const Effects = @import("Effects.zig");
const History = @import("History.zig");
const Selection = @import("Selection.zig");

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

/// When keys go as Windows' key records (win32-input-mode); the host's
/// choice, since only it has the keys' codes.
pub const Win32Keys = enum {
    off,
    /// When the program asks (`modes.win32_input`), unless it asked for the
    /// Kitty protocol too.
    asked,
    /// Whatever the modes are: for a console server, which takes records
    /// and gives the program what its modes ask for.
    always,
};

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
    /// Keys as Windows' key records (win32-input-mode, 9001), as the
    /// Windows pseudo console asks.
    win32_input: bool = false,
    /// The Kitty keyboard protocol's flags the program set (`CSI > u`).
    kitty_keys: u8 = 0,
    /// xterm's modifyOtherKeys, state 2 (`CSI > 4 ; 2 m`).
    modify_other_keys: bool = false,
};

/// The colors the host draws with, which the program's questions about
/// them are answered with (`OSC 4`, 10, 11, 12).
pub const Colors = struct {
    fg: [3]u8,
    bg: [3]u8,
    cursor: ?[3]u8 = null,
    /// Colors 0 to 15; 16 to 255 are xterm's.
    basic: [16][3]u8 = cell.basic,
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
win32_keys: Win32Keys = .off,
terminal: c.GhosttyTerminal,
render: c.GhosttyRenderState,
effects: *Effects,
/// The first row of the main screen at the last change, which tells how
/// many lines output pushed into the history (`count`): a line pushed
/// stays where it was as the screen moves down past it, while a scroll
/// region below it leaves it alone.
anchor: c.GhosttyTrackedGridRef = null,
/// Its line, counted from the top of the lines the terminal keeps.
anchor_y: u32 = 0,
/// Set while a resize is read, whose lines into the history are counted
/// by the history's growth alone.
resized: bool = false,
/// Whether the render state was brought up to date at the last change.
rendered: bool = false,
/// The lines the terminal keeps above the screen in use, `history.count`
/// of them the newest.
kept: usize = 0,
title_buf: [max_title]u8 = undefined,
title_len: usize = 0,
/// Counts the titles set, the same again included.
title_count: u64 = 0,

/// A screen of `columns` by `rows` (each at least 1) keeping up to
/// `history_limit` lines scrolled off its top. Panics if libghostty-vt
/// refuses arguments it documents as good (a broken invariant).
pub fn init(gpa: Allocator, columns: u16, rows: u16, history_limit: usize) Allocator.Error!Screen {
    ghostty.require();
    const cols = @max(columns, 1);
    const r = @max(rows, 1);
    const effects = try orOomOf(*Effects, Effects.create(gpa));
    errdefer effects.destroy();
    var t: c.GhosttyTerminal = null;
    try must(c.ghostty_terminal_new(&effects.lib_gpa, &t, cols, r));
    errdefer c.ghostty_terminal_free(t);
    try orOom(effects.attach(t));
    try keep(t, history_limit, cols);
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
    self.write(bytes);
    self.refresh();
}

/// The same without reading what it changed (`host.put`).
pub fn write(self: *Screen, bytes: []const u8) void {
    c.ghostty_terminal_vt_write(self.terminal, bytes.ptr, bytes.len);
    self.tell(.{ .text = bytes });
}

/// Has who follows the screen do `op` too.
pub fn tell(self: *const Screen, op: replay.Op) void {
    if (self.effects.follower) |f| f.func(f.ctx, op);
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

/// Whether keys go as Windows' key records now, releases and the keys of
/// modifiers too.
pub fn takesKeyRecords(self: *const Screen) bool {
    return switch (self.win32_keys) {
        .off => false,
        .asked => self.modes.win32_input and self.modes.kitty_keys == 0,
        .always => true,
    };
}

/// The bytes of key `ev` for the program, as its modes ask, into `buf`
/// (128 bytes suffice); empty for a key that sends nothing.
pub fn encodeKey(self: *Screen, buf: []u8, ev: keys.Event) []const u8 {
    return self.effects.keys.encode(self.terminal, self.takesKeyRecords(), buf, ev);
}

/// The bytes of mouse event `ev` for the program, as its modes ask, into
/// `buf` (128 bytes suffice); empty when it is not reported.
pub fn encodeMouse(self: *Screen, buf: []u8, ev: mouse.Event) []const u8 {
    return self.effects.mouse.encode(self.terminal, self.columns, self.rows, buf, ev);
}

/// Answers the program's questions about the colors with `colors`.
pub fn setColors(self: *Screen, colors: Colors) void {
    const t = self.terminal;
    var fg = rgb(colors.fg);
    var bg = rgb(colors.bg);
    _ = c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &fg);
    _ = c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &bg);
    if (colors.cursor) |v| {
        var cur = rgb(v);
        _ = c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cur);
    } else _ = c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, null);
    var palette: [256]c.GhosttyColorRgb = undefined;
    for (&palette, 0..) |*p, i| p.* = rgb(if (i < 16) colors.basic[i] else cell.paletteRgb(@intCast(i)));
    _ = c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette);
}

fn rgb(v: [3]u8) c.GhosttyColorRgb {
    return .{ .r = v[0], .g = v[1], .b = v[2] };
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
    if (e.lines.get(i)) |cells| if (cells.len == self.columns) return cells;
    const cells = e.gpa.alloc(Cell, self.columns) catch return &.{};
    read.line(self.terminal, self.screenY(i), cells);
    e.lines.put(e.gpa, i, cells) catch {
        e.gpa.free(cells);
        return &.{};
    };
    return cells;
}

/// Whether line `i` of the history and the screen wrapped at the right
/// edge into the next, so that the two are one line of the program's.
pub fn wrapped(self: *const Screen, i: usize) bool {
    if (i >= self.lineCount()) return false;
    return read.wrapped(self.terminal, self.screenY(i));
}

/// The folder the program last named (`OSC 7`), as it wrote it: a `file:`
/// address most often; empty for none. Valid until the screen changes.
pub fn folder(self: *const Screen) []const u8 {
    var s: c.GhosttyString = .{};
    if (c.ghostty_terminal_get(self.terminal, c.GHOSTTY_TERMINAL_DATA_PWD, &s) != c.GHOSTTY_SUCCESS or s.len == 0) return "";
    return s.ptr[0..s.len];
}

/// The link of the cell at `column` of line `i` (`OSC 8`), in `buf`; null
/// for none, or for one longer than `buf`.
pub fn hyperlink(self: *const Screen, buf: []u8, i: usize, column: u16) ?[]const u8 {
    if (i >= self.lineCount() or column >= self.columns) return null;
    const r = read.ref(self.terminal, column, self.screenY(i)) orelse return null;
    var n: usize = 0;
    if (c.ghostty_grid_ref_hyperlink_uri(&r, buf.ptr, buf.len, &n) != c.GHOSTTY_SUCCESS or n == 0) return null;
    return buf[0..n];
}

/// A place in the lines that moves with them as output and a new size move
/// them (a tracked grid reference); `unpin` lets it go.
pub const Pin = struct { ref: c.GhosttyTrackedGridRef };

/// Pins `p`.
pub fn pin(self: *const Screen, p: Selection.Point) Allocator.Error!Pin {
    var out: Pin = .{ .ref = null };
    const at: c.GhosttyPoint = .{ .tag = c.GHOSTTY_POINT_TAG_SCREEN, .value = .{ .coordinate = .{ .x = @min(p.column, self.columns - 1), .y = self.screenY(@min(p.line, self.lineCount() - 1)) } } };
    try must(c.ghostty_terminal_grid_ref_track(self.terminal, at, &out.ref));
    return out;
}

pub fn unpin(_: *const Screen, p: Pin) void {
    c.ghostty_tracked_grid_ref_free(p.ref);
}

/// Where `p` is now; null if its line left the history shown.
pub fn pinned(self: *const Screen, p: Pin) ?Selection.Point {
    var at: c.GhosttyPointCoordinate = .{};
    if (c.ghostty_tracked_grid_ref_point(p.ref, c.GHOSTTY_POINT_TAG_SCREEN, &at) != c.GHOSTTY_SUCCESS) return null;
    const top = self.kept - self.history.count;
    if (at.y < top) return null;
    return .{ .line = at.y - top, .column = at.x };
}

/// Line `i`'s line among those the terminal keeps, which may be more than
/// the history shows.
fn screenY(self: *const Screen, i: usize) u32 {
    return @intCast(self.kept - self.history.count + i);
}

/// Back to the state of a new screen, keeping its size; the history goes.
pub fn reset(self: *Screen) void {
    c.ghostty_terminal_reset(self.terminal);
    self.tell(.reset);
    self.refresh();
}

/// A new size (each at least 1). The main screen's lines wrap again at
/// the new width; lines the cursor would leave below the screen go into
/// the history.
pub fn resize(self: *Screen, columns: u16, rows: u16) Allocator.Error!void {
    const cols = @max(columns, 1);
    const r = @max(rows, 1);
    if (cols == self.columns and r == self.rows) return;
    // a page of fewer columns has more lines, and lines wrap into more
    if (cols < self.columns) try keep(self.terminal, self.history.limit, cols);
    try must(c.ghostty_terminal_resize(self.terminal, cols, r, 1, 1));
    if (cols > self.columns) try keep(self.terminal, self.history.limit, cols);
    self.columns = cols;
    self.rows = r;
    self.tell(.{ .size = .{ .columns = cols, .rows = r } });
    // lines wrapped again move the anchor without any going into the history
    self.resized = true;
    defer self.resized = false;
    self.refresh();
}

/// The most bytes the rows of one of libghostty-vt's pages take: 215 rows
/// of 215 columns by its `std_capacity`, which other widths divide anew, and
/// what aligning them may add.
const page_bytes = 400_000;

/// Has terminal `t` keep `limit` lines at `columns` columns. Once past its own
/// limit it drops its oldest page whole, so that is a page more than `limit`;
/// its limit in bytes, two pages where none is set, goes.
fn keep(t: c.GhosttyTerminal, limit: usize, columns: u16) Allocator.Error!void {
    const page_lines = page_bytes / (@sizeOf(c.GhosttyRow) + @as(usize, columns) * @sizeOf(c.GhosttyCell));
    var lines = if (limit == 0) 0 else limit +| page_lines;
    try must(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines));
    var bytes: usize = std.math.maxInt(usize);
    if (limit != 0) try must(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes));
}

/// Reads what a change outside `feed` left (`host.zig`).
pub fn refresh(self: *Screen) void {
    self.version +%= 1;
    const before: Before = .{ .count = self.history.count, .total = self.history.total, .alternate = self.on_alternate };
    self.sync();
    self.forget(before);
}

/// What `forget` compares a change with.
const Before = struct { count: usize, total: u64, alternate: bool };

/// Forgets the lines read that a change changed: all of them on a new size
/// or screen, else the rows the render state says changed, after moving
/// the rest up by the lines dropped from the history's top.
fn forget(self: *Screen, before: Before) void {
    const e = self.effects;
    const lines = &e.lines;
    defer _ = c.ghostty_render_state_clean(self.render);
    var dirty: c.GhosttyRenderStateDirty = c.GHOSTTY_RENDER_STATE_DIRTY_FULL;
    if (self.rendered) _ = c.ghostty_render_state_get(self.render, c.GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty);
    const pushed: usize = @intCast(self.history.total -% before.total);
    if (self.resized or before.alternate != self.on_alternate or dirty == c.GHOSTTY_RENDER_STATE_DIRTY_FULL or before.count + pushed < self.history.count) {
        lines.clear(e.gpa);
        return;
    }
    lines.shift(e.gpa, before.count + pushed - self.history.count);
    if (dirty == c.GHOSTTY_RENDER_STATE_DIRTY_FALSE) return;
    var it = e.rows;
    if (c.ghostty_render_state_get(self.render, c.GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, @ptrCast(&it)) != c.GHOSTTY_SUCCESS) {
        lines.clear(e.gpa);
        return;
    }
    var y: u16 = 0;
    while (c.ghostty_render_state_row_iterator_next_dirty(it, &y)) lines.drop(e.gpa, self.history.count + y);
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
        self.title_count +%= 1;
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
/// change, from where its first row (`anchor`) went: lines dropped from
/// the top of what the terminal keeps move it up. Where one change pushed so
/// many that the row went itself, every line there was counts as dropped.
fn count(self: *Screen, kept: usize) void {
    var p: c.GhosttyPointCoordinate = .{};
    const before = self.kept;
    const pushed: usize = if (self.resized)
        kept -| before
    else if (c.ghostty_tracked_grid_ref_point(self.anchor, c.GHOSTTY_POINT_TAG_SCREEN, &p) == c.GHOSTTY_SUCCESS)
        (kept + (self.anchor_y -| p.y)) -| before
    else if (kept == 0)
        // a reset
        0
    else
        // pages dropped, which may leave fewer than the limit, or a reset with
        // output after it
        kept + self.rows;
    self.history.total +%= pushed;
    self.kept = kept;
    self.track() catch {};
}

/// Puts `anchor` on the main screen's first row.
fn track(self: *Screen) Allocator.Error!void {
    if (self.on_alternate) return;
    const y: u32 = @intCast(self.kept);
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
    m.autowrap = modeOf(t, 7, false);
    m.insert = modeOf(t, 4, true);
    m.application_cursor = modeOf(t, 1, false);
    m.bracketed_paste = modeOf(t, 2004, false);
    m.focus_events = modeOf(t, 1004, false);
    m.mouse_sgr = modeOf(t, 1006, false);
    m.win32_input = modeOf(t, 9001, false);
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, &m.kitty_keys);
    _ = c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_MODIFY_OTHER_KEYS_STATE_2, &m.modify_other_keys);
    m.mouse = if (modeOf(t, 1003, false)) .any else if (modeOf(t, 1002, false)) .button else if (modeOf(t, 1000, false)) .normal else if (modeOf(t, 9, false)) .x10 else .off;
    // the cursor's look, as the render state resolves it
    self.rendered = c.ghostty_render_state_update(self.render, t) == c.GHOSTTY_SUCCESS;
    if (!self.rendered) return;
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
pub fn modeOf(t: c.GhosttyTerminal, n: u16, ansi: bool) bool {
    var q: c.GhosttyTerminalModeConfig = .{ .mode = c.ghostty_mode_new(n, ansi) };
    if (c.ghostty_terminal_get(t, c.GHOSTTY_TERMINAL_DATA_MODE, &q) != c.GHOSTTY_SUCCESS) return false;
    return q.value;
}

/// A call whose only failure on good arguments is memory.
fn must(r: c.GhosttyResult) Allocator.Error!void {
    return orOom(ghostty.check(r));
}

fn orOom(r: ghostty.Error!void) Allocator.Error!void {
    r catch |err| return oom(err);
}

fn orOomOf(comptime T: type, r: ghostty.Error!T) Allocator.Error!T {
    return r catch |err| return oom(err);
}

fn oom(err: ghostty.Error) Allocator.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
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
        _ = @import("_test/lines.zig");
        _ = @import("_test/links.zig");
        _ = @import("_test/encode.zig");
        _ = @import("_test/conpty.zig");
    }
}
