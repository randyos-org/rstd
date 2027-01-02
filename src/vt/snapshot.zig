//! A screen as the operations that make one like it (`replay.zig`): its
//! history and its lines, those of the main screen under an alternate one
//! too, the look of each cell as `Cell` has it, links, the modes, the tab
//! stops, the scrolling region, the cursor, the character sets, the title.
//!
//! Left out: the colors a program set for the palette, the cursor saved by a
//! program on the screen it is on, and the Kitty keyboard flags of the screen
//! that is not shown.

const std = @import("std");
const rstd = @import("rstd");
const ghostty = @import("ghostty.zig");
const host = rstd.vt.host;
const replay = rstd.vt.replay;
const sgr = rstd.vt.sgr;
const Cell = @import("cell.zig").Cell;
const Screen = rstd.vt.Screen;

const c = ghostty.c;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

const alternate_modes = [_]host.Mode{ .{ .number = 1049 }, .{ .number = 1047 }, .{ .number = 47 } };
const insert: host.Mode = .{ .number = 4, .ansi = true };

pub const Error = Allocator.Error || error{
    /// A sequence of the program's is only half there: to be tried again
    /// after more output.
    HalfSequence,
};

/// Writes `screen` as operations to `out`, `history` of the lines above it at
/// most. What it looks at under an alternate screen it switches to and back,
/// which its follower is not told of; the screen is as before, but for the
/// colors of an underline its cursor writes with.
pub fn write(gpa: Allocator, screen: *Screen, history: usize, out: *replay.Recorder) Error!void {
    if (!host.betweenSequences(screen)) return error.HalfSequence;
    out.add(.reset);
    out.add(.{ .size = .{ .columns = screen.columns, .rows = screen.rows } });
    var text: Writer.Allocating = .init(gpa);
    defer text.deinit();
    const follower = screen.effects.follower;
    screen.effects.follower = null;
    defer screen.effects.follower = follower;
    body(gpa, screen, history, &text.writer) catch return error.OutOfMemory;
    // the lines wrap as they are written, whatever the program's mode is
    out.add(.{ .mode = .{ .mode = host.autowrap, .value = true, .lasting = true } });
    out.add(.{ .text = text.written() });
    for ([_]host.Mode{ host.autowrap, host.newline }) |m| {
        out.add(.{ .mode = .{ .mode = m, .value = host.isSetByDefault(screen, m), .lasting = true } });
        out.add(.{ .mode = .{ .mode = m, .value = host.isSet(screen, m), .lasting = false } });
    }
    if (screen.title().len != 0) out.add(.{ .title = screen.title() });
    if (out.lost) return error.OutOfMemory;
}

/// The lines of the main screen as text with their looks, `history` of those
/// above it at most and none of the modes, up to the last that is not
/// blank: what a program that ended leaves to be read, for a screen as wide.
/// Nothing while an alternate screen is shown or a sequence is half there.
pub fn remains(screen: *const Screen, history: usize, w: *Writer) Writer.Error!void {
    if (screen.on_alternate or !host.betweenSequences(screen)) return;
    var end = screen.lineCount();
    while (end != 0 and blankLine(screen, end - 1)) end -= 1;
    try lines(screen, screen.history.count -| history, end, w);
    if (end != 0) try w.writeAll("\r\n");
}

fn blankLine(screen: *const Screen, i: usize) bool {
    for (screen.line(i)) |*cell| if (!blank(cell)) return false;
    return true;
}

fn body(gpa: Allocator, screen: *Screen, history: usize, w: *Writer) (Writer.Error || Allocator.Error)!void {
    if (screen.on_alternate) try under(screen, history, w);
    if (!screen.on_alternate) try lines(screen, screen.history.count -| history, screen.lineCount(), w) else try rows(screen, w);
    try rest(gpa, screen, w);
}

/// The main screen, and the switch to the alternate one.
fn under(screen: *Screen, history: usize, w: *Writer) Writer.Error!void {
    var set: [alternate_modes.len]bool = undefined;
    for (alternate_modes, &set) |m, *s| s.* = host.isSet(screen, m);
    const origin = host.isSet(screen, host.origin);
    const cursor = screen.cursor;
    const pen = host.pen(screen);
    screen.feed("\x1b[?47l");
    // 1049 saved the cursor as it switched
    if (set[0]) screen.feed("\x1b8");
    try lines(screen, screen.history.count -| history, screen.lineCount(), w);
    try position(screen, w);
    screen.feed("\x1b[?47h");
    var buf: [sgr.max]u8 = undefined;
    screen.feed(sgr.sequence(&buf, pen));
    host.setNow(screen, host.origin, false);
    host.setCursor(screen, cursor.column, cursor.row);
    host.setNow(screen, host.origin, origin);
    for (alternate_modes, set) |m, s| host.setNow(screen, m, s);
    try w.writeAll(if (set[0]) "\x1b[?1049h" else if (set[1]) "\x1b[?1047h" else "\x1b[?47h");
    try w.writeAll("\x1b[m\x1b[H");
}

fn position(screen: *const Screen, w: *Writer) Writer.Error!void {
    var buf: [sgr.max]u8 = undefined;
    try w.writeAll(sgr.sequence(&buf, host.pen(screen)));
    try w.print("\x1b[{d};{d}H", .{ @as(u32, screen.cursor.row) + 1, @as(u32, screen.cursor.column) + 1 });
}

/// The lines from `first` to `n`, each on the next row, those that wrapped as one.
fn lines(screen: *const Screen, first: usize, n: usize, w: *Writer) Writer.Error!void {
    for (@min(first, n)..n) |i| {
        const wraps = i + 1 < n and screen.wrapped(i);
        try line(screen, i, wraps, w);
        if (!wraps and i + 1 < n) try w.writeAll("\r\n");
    }
}

/// The screen's rows, each at its place.
fn rows(screen: *const Screen, w: *Writer) Writer.Error!void {
    for (0..screen.rows) |r| {
        try w.print("\x1b[{d}H", .{r + 1});
        try line(screen, screen.history.count + r, false, w);
    }
}

/// Line `i`'s cells, all of them or up to the last that is not blank.
fn line(screen: *const Screen, i: usize, whole: bool, w: *Writer) Writer.Error!void {
    const cells = screen.line(i);
    var end = cells.len;
    if (!whole) while (end != 0 and blank(&cells[end - 1])) {
        end -= 1;
    };
    var style: @FieldType(Cell, "style") = .{};
    var buf: [sgr.max]u8 = undefined;
    var links: [2][2048]u8 = undefined;
    var link: []const u8 = "";
    var next: u1 = 0;
    for (cells[0..end], 0..) |*cell, x| {
        if (cell.part == .right or cell.part == .pad) continue;
        if (!std.meta.eql(style, cell.style)) try w.writeAll(sgr.sequence(&buf, cell.style));
        style = cell.style;
        const uri = if (cell.link) screen.hyperlink(&links[next], i, @intCast(x)) orelse "" else "";
        if (!std.mem.eql(u8, uri, link)) {
            try w.print("\x1b]8;;{s}\x1b\\", .{uri});
            link = uri;
            next +%= 1;
        }
        try w.print("{u}", .{cell.char});
        for (cell.joined()) |m| try w.print("{u}", .{m});
    }
    if (link.len != 0) try w.writeAll("\x1b]8;;\x1b\\");
    if (!std.meta.eql(style, .{})) try w.writeAll("\x1b[m");
}

fn blank(cell: *const Cell) bool {
    return cell.char == ' ' and cell.joined().len == 0 and !cell.link and std.meta.eql(cell.style, .{});
}

/// The state beside the cells, as libghostty-vt writes it. It writes it only
/// after some text: the first cell, which is written over itself.
fn rest(gpa: Allocator, screen: *Screen, w: *Writer) (Writer.Error || Allocator.Error)!void {
    const t = screen.terminal;
    // the switch is made already, and inserting would move the first line
    const quiet = alternate_modes ++ [_]host.Mode{insert};
    var set: [quiet.len]bool = undefined;
    for (quiet, &set) |m, *s| {
        s.* = host.isSet(screen, m);
        if (s.*) host.setNow(screen, m, false);
    }
    defer for (quiet, set) |m, s| if (s) host.setNow(screen, m, true);

    var f: c.GhosttyFormatter = null;
    try must(c.ghostty_formatter_terminal_new(&screen.effects.lib_gpa, &f, t));
    defer c.ghostty_formatter_free(f);
    var emit: c.GhosttyFormatterFormat = c.GHOSTTY_FORMATTER_FORMAT_VT;
    try must(c.ghostty_formatter_set(f, c.GHOSTTY_FORMATTER_OPT_EMIT, &emit));
    var extras: c.GhosttyFormatterExtras = c.GHOSTTY_FORMATTER_EXTRAS_ALL & ~@as(u32, c.GHOSTTY_FORMATTER_EXTRA_PALETTE);
    try must(c.ghostty_formatter_set(f, c.GHOSTTY_FORMATTER_OPT_EXTRAS, &extras));
    const at: c.GhosttyPoint = .{ .tag = c.GHOSTTY_POINT_TAG_ACTIVE, .value = .{ .coordinate = .{ .x = 0, .y = 0 } } };
    var ref: c.GhosttyGridRef = .{};
    try must(c.ghostty_terminal_grid_ref(t, at, &ref));
    const selection: c.GhosttySelection = .{ .start = ref, .end = ref, .rectangle = false };
    try must(c.ghostty_formatter_set(f, c.GHOSTTY_FORMATTER_OPT_SELECTION, &selection));
    try w.writeAll("\x1b[H");
    var n: usize = 0;
    _ = c.ghostty_formatter_format_buf(f, null, 0, &n);
    const buf = try gpa.alloc(u8, n);
    defer gpa.free(buf);
    if (n != 0) try must(c.ghostty_formatter_format_buf(f, buf.ptr, buf.len, &n));
    try w.writeAll(buf[0..n]);
    if (set[quiet.len - 1]) try w.writeAll("\x1b[4h");
    const m = &screen.modes;
    if (m.cursor_shape != .block or m.cursor_blink) try w.print("\x1b[{d} q", .{@as(u8, switch (m.cursor_shape) {
        .block => 2,
        .underline => 4,
        .bar => 6,
    }) - @intFromBool(m.cursor_blink)});
}

fn must(r: c.GhosttyResult) Allocator.Error!void {
    ghostty.check(r) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unexpected => @panic("libghostty-vt refused a documented argument"),
    };
}
