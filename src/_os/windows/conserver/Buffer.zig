//! A console's screen buffer: its screen, and what that has not itself.
//! Used with the screen's lock held.
const std = @import("std");
const Screen = @import("../../../vt/Screen.zig");
const host = @import("../../../vt/host.zig");
const sgr = @import("../../../vt/sgr.zig");
const attributes = @import("attributes.zig");
const output = @import("output.zig");
const Painter = @import("Painter.zig");

const Buffer = @This();

pub const Number = u16;

/// The number of the buffer a console starts with.
pub const main: Number = 0;

number: Number,
/// The terminal's while the buffer is the active one, else one of its own.
screen: *Screen,
/// The handles that are open on it.
handles: usize = 0,
/// `ENABLE_PROCESSED_OUTPUT` and `ENABLE_VIRTUAL_TERMINAL_PROCESSING`; the
/// screen has the others.
output_modes: output.Modes = .{ .vt = true },
/// `ENABLE_LVB_GRID_WORLDWIDE`, which changes nothing here.
grid: bool = false,
/// The cursor's height in hundredths of a cell; the screen shows its own.
cursor_size: u32 = 25,
popup_attributes: u16 = attributes.default_popup,

const mode_processed: u32 = 0x1;
const mode_wrap: u32 = 0x2;
const mode_vt: u32 = 0x4;
const mode_no_auto_return: u32 = 0x8;
const mode_grid: u32 = 0x10;

pub fn outputMode(self: *const Buffer) u32 {
    var mode: u32 = 0;
    if (self.output_modes.processed) mode |= mode_processed;
    if (host.isSet(self.screen, host.autowrap)) mode |= mode_wrap;
    if (self.output_modes.vt) mode |= mode_vt;
    if (!host.isSet(self.screen, host.newline)) mode |= mode_no_auto_return;
    if (self.grid) mode |= mode_grid;
    return mode;
}

/// False for a mode there is not.
pub fn setOutputMode(self: *Buffer, mode: u32) bool {
    if (mode & ~@as(u32, 0x1F) != 0) return false;
    const changed = mode ^ self.outputMode();
    self.output_modes = .{ .processed = mode & mode_processed != 0, .vt = mode & mode_vt != 0 };
    self.grid = mode & mode_grid != 0;
    // half a sequence is not finished by text
    if (changed & mode_vt != 0 and !self.output_modes.vt) host.send(self.screen, "");
    if (changed & mode_wrap != 0) host.set(self.screen, host.autowrap, mode & mode_wrap != 0);
    if (changed & mode_no_auto_return != 0) host.set(self.screen, host.newline, mode & mode_no_auto_return == 0);
    return true;
}

pub fn setAttributes(self: *Buffer, value: u16) void {
    var buf: [sgr.max]u8 = undefined;
    host.send(self.screen, sgr.sequence(&buf, attributes.toStyle(value)));
}

pub fn setCursorVisible(self: *Buffer, visible: bool) void {
    showCursor(self.screen, visible);
}

fn showCursor(screen: *Screen, visible: bool) void {
    if (screen.modes.cursor_visible != visible) host.send(screen, if (visible) "\x1b[?25h" else "\x1b[?25l");
}

/// Makes the cells of `to`, its cursor, its modes for output and the look
/// of what is written next those of `from`, which has its size. The scroll
/// region is the whole screen after it.
pub fn copy(from: *const Screen, to: *Screen) void {
    host.send(to, "\x1b[r");
    for ([_]host.Mode{ host.autowrap, host.newline, host.origin }) |mode| {
        const value = host.isSet(from, mode);
        if (host.isSet(to, mode) != value) host.set(to, mode, value);
    }
    var buf: [16]u8 = undefined;
    const shape = @as(u8, @backingInt(from.modes.cursor_shape)) * 2 + @as(u8, if (from.modes.cursor_blink) 1 else 2);
    if (from.modes.cursor_shape != to.modes.cursor_shape or from.modes.cursor_blink != to.modes.cursor_blink) {
        host.send(to, std.fmt.bufPrint(&buf, "\x1b[{d} q", .{shape}) catch unreachable);
    }
    var painter: Painter = .begin(to);
    for (0..to.rows) |r| {
        const cells = from.row(@intCast(r));
        const same = for (cells, to.row(@intCast(r))) |*a, *b| {
            if (!std.meta.eql(a.*, b.*)) break false;
        } else true;
        if (!same) painter.row(0, @intCast(r), cells);
    }
    painter.cursor = host.cursor(from);
    painter.pen = host.pen(from);
    painter.inserts = from.modes.insert;
    painter.end();
    showCursor(to, from.modes.cursor_visible);
}
