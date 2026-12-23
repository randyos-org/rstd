//! What a console's host does to a screen beside `Screen.feed`: a mode set
//! outside the program's output, the cursor put somewhere, the look the next
//! character takes, a title. Windows' console functions ask for these
//! (`rstd.windows.conserver`), which know no sequences.
const std = @import("std");
const cell = @import("cell.zig");
const ghostty = @import("ghostty.zig");
const read = @import("read.zig");
const Screen = @import("Screen.zig");

const c = ghostty.c;

/// ANSI's mode that makes a line feed go to the first column too (LNM).
pub const newline: Mode = .{ .number = 20, .ansi = true };
/// DEC's mode that wraps at the right edge (DECAWM).
pub const autowrap: Mode = .{ .number = 7 };
/// DEC's mode that counts rows from the scroll region's top (DECOM).
pub const origin: Mode = .{ .number = 6 };

pub const Mode = struct { number: u16, ansi: bool = false };

/// Whether `mode` is set.
pub fn isSet(screen: *const Screen, mode: Mode) bool {
    return Screen.modeOf(screen.terminal, mode.number, mode.ansi);
}

/// Sets `mode`, also as what a full reset (RIS) sets it back to.
pub fn set(screen: *Screen, mode: Mode, value: bool) void {
    var config: c.GhosttyTerminalModeConfig = .{ .mode = c.ghostty_mode_new(mode.number, mode.ansi), .value = value };
    _ = c.ghostty_terminal_set(screen.terminal, c.GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &config);
    screen.refresh();
}

/// Reads `sequences` of the host's own. A sequence of the program's that
/// was under way is given up, as nothing can come between its parts.
pub fn send(screen: *Screen, sequences: []const u8) void {
    var ground = true;
    _ = c.ghostty_terminal_get(screen.terminal, c.GHOSTTY_TERMINAL_DATA_VT_GROUND, &ground);
    if (!ground) put(screen, "\x18");
    screen.feed(sequences);
}

/// Reads output as `Screen.feed` does, but leaves the screen's fields as
/// they were until `feed` or `Screen.refresh`: for output in many pieces.
pub fn put(screen: *Screen, bytes: []const u8) void {
    c.ghostty_terminal_vt_write(screen.terminal, bytes.ptr, bytes.len);
}

/// The cursor now, `put` included.
pub fn cursor(screen: *const Screen) Screen.Cursor {
    var at: Screen.Cursor = .{};
    _ = c.ghostty_terminal_get(screen.terminal, c.GHOSTTY_TERMINAL_DATA_CURSOR_X, &at.column);
    _ = c.ghostty_terminal_get(screen.terminal, c.GHOSTTY_TERMINAL_DATA_CURSOR_Y, &at.row);
    _ = c.ghostty_terminal_get(screen.terminal, c.GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP, &at.pending_wrap);
    return at;
}

/// The cell there, `put` included.
pub fn cellAt(screen: *const Screen, column: u16, row: u16) cell.Cell {
    const r = refAt(screen, column, row) orelse return .{};
    return read.cellOf(&r);
}

/// Whether the cell there is the second of a wide character's, `put` included.
pub fn isTail(screen: *const Screen, column: u16, row: u16) bool {
    const r = refAt(screen, column, row) orelse return false;
    return read.partOf(&r) == .right;
}

fn refAt(screen: *const Screen, column: u16, row: u16) ?c.GhosttyGridRef {
    const at: c.GhosttyPoint = .{ .tag = c.GHOSTTY_POINT_TAG_ACTIVE, .value = .{ .coordinate = .{ .x = column, .y = row } } };
    var r: c.GhosttyGridRef = .{};
    return if (c.ghostty_terminal_grid_ref(screen.terminal, at, &r) == c.GHOSTTY_SUCCESS) r else null;
}

/// Puts the cursor at `column` and `row`, whatever the scroll region.
pub fn setCursor(screen: *Screen, column: u16, row: u16) void {
    send(screen, "");
    putCursor(screen, column, row);
    screen.refresh();
}

/// The same as `put` does things: between sequences only.
pub fn putCursor(screen: *Screen, column: u16, row: u16) void {
    var config: c.GhosttyTerminalModeConfig = .{ .mode = c.ghostty_mode_new(origin.number, false) };
    const relative = isSet(screen, origin);
    if (relative) _ = c.ghostty_terminal_set(screen.terminal, c.GHOSTTY_TERMINAL_OPT_MODE, &config);
    var buf: [32]u8 = undefined;
    put(screen, std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ @as(u32, row) + 1, @as(u32, column) + 1 }) catch unreachable);
    config.value = true;
    if (relative) _ = c.ghostty_terminal_set(screen.terminal, c.GHOSTTY_TERMINAL_OPT_MODE, &config);
}

/// The look the next character takes.
pub fn pen(screen: *const Screen) cell.Style {
    var s: c.GhosttyStyle = .{};
    if (c.ghostty_terminal_get(screen.terminal, c.GHOSTTY_TERMINAL_DATA_CURSOR_SGR_STYLE, &s) != c.GHOSTTY_SUCCESS) return .{};
    return read.styleOf(&s);
}

/// Sets the title, `Screen.max_title` bytes of it shown.
pub fn setTitle(screen: *Screen, title: []const u8) void {
    var s: c.GhosttyString = .{ .ptr = title.ptr, .len = title.len };
    _ = c.ghostty_terminal_set(screen.terminal, c.GHOSTTY_TERMINAL_OPT_TITLE, &s);
    screen.effects.title_changed = true;
    screen.refresh();
}

test {
    if (ghostty.available) _ = @import("_test/host.zig");
}
