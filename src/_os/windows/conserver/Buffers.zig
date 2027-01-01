//! A console's screen buffers. The active one is on the terminal's screen,
//! any other on a screen of its own; one a program made is shown on the
//! terminal's alternate screen, where nothing is lost of the first one's.
//! All have the terminal's size. Used with the screen's lock held. Learned
//! from microsoft/terminal's `src/host/screenInfo.cpp` and `directio.cpp`.
const std = @import("std");
const Screen = @import("../../../vt/Screen.zig");
const attributes = @import("attributes.zig");
const host = @import("../../../vt/host.zig");
const cell = @import("../../../vt/cell.zig");
const Painter = @import("Painter.zig");
const Buffer = @import("Buffer.zig");

const Buffers = @This();
const Allocator = std.mem.Allocator;

first: Buffer,
/// Those programs made, the newest last.
others: std.ArrayList(*Buffer) = .empty,
active: Buffer.Number = Buffer.main,
last: Buffer.Number = Buffer.main,
/// Whether the terminal was put on its alternate screen here, not by the
/// first buffer's program.
entered: bool = false,

pub fn init(terminal: *Screen) Buffers {
    return .{ .first = .{ .number = Buffer.main, .screen = terminal } };
}

pub fn deinit(self: *Buffers, gpa: Allocator) void {
    if (self.active != Buffer.main) free(gpa, self.first.screen);
    for (self.others.items) |b| {
        if (b.number != self.active) free(gpa, b.screen);
        gpa.destroy(b);
    }
    self.others.deinit(gpa);
}

fn free(gpa: Allocator, screen: *Screen) void {
    screen.deinit();
    gpa.destroy(screen);
}

/// The buffer of that number, or the active one where it is gone.
pub fn of(self: *Buffers, number: Buffer.Number) *Buffer {
    return self.find(number) orelse self.find(self.active).?;
}

pub fn find(self: *Buffers, number: Buffer.Number) ?*Buffer {
    if (number == Buffer.main) return &self.first;
    for (self.others.items) |b| if (b.number == number) return b;
    return null;
}

/// A screen as large as the terminal's.
fn blank(gpa: Allocator, terminal: *const Screen) Allocator.Error!*Screen {
    const screen = try gpa.create(Screen);
    errdefer gpa.destroy(screen);
    screen.* = try .init(gpa, terminal.columns, terminal.rows, 0);
    host.set(screen, host.newline, true);
    return screen;
}

/// A new buffer, not shown, with the look of what the active one's programs
/// write next. It has one handle.
pub fn add(self: *Buffers, gpa: Allocator) Allocator.Error!*Buffer {
    const active = self.of(self.active);
    try self.others.ensureUnusedCapacity(gpa, 1);
    const number = while (true) {
        self.last +%= 1;
        if (self.find(self.last) == null) break self.last;
    };
    const look = attributes.fromStyle(host.pen(active.screen));
    const cells = try gpa.alloc(cell.Cell, active.screen.columns);
    defer gpa.free(cells);
    @memset(cells, .{ .style = attributes.toStyle(look) });
    const buffer = try gpa.create(Buffer);
    errdefer gpa.destroy(buffer);
    buffer.* = .{ .number = number, .screen = try blank(gpa, active.screen), .handles = 1, .popup_attributes = look };
    // blanks of that look, which erased cells have only the background of
    var painter: Painter = .begin(buffer.screen);
    painter.pen = cells[0].style;
    for (0..active.screen.rows) |r| painter.row(0, @intCast(r), cells);
    painter.end();
    self.others.appendAssumeCapacity(buffer);
    return buffer;
}

/// Shows `buffer` on the terminal's screen.
pub fn activate(self: *Buffers, gpa: Allocator, buffer: *Buffer) Allocator.Error!void {
    if (buffer.number == self.active) return;
    const from = self.of(self.active);
    const terminal = from.screen;
    const kept = try blank(gpa, terminal);
    host.send(terminal, "");
    Buffer.copy(terminal, kept);
    if (buffer.number == Buffer.main) {
        if (self.entered) host.send(terminal, "\x1b[?1047l");
        self.entered = false;
    } else {
        if (!terminal.on_alternate) {
            // not 1049, which is where the program saved its cursor
            host.send(terminal, "\x1b[?1047h");
            self.entered = true;
        }
        host.send(terminal, "\x1b[m\x1b[2J");
    }
    Buffer.copy(buffer.screen, terminal);
    free(gpa, buffer.screen);
    from.screen = kept;
    buffer.screen = terminal;
    self.active = buffer.number;
}

/// One handle less. A buffer with none left is gone, the first one aside;
/// after the active one the newest is shown.
pub fn close(self: *Buffers, gpa: Allocator, number: Buffer.Number) void {
    const buffer = self.find(number) orelse return;
    buffer.handles -|= 1;
    if (buffer.handles != 0 or number == Buffer.main) return;
    if (number == self.active) {
        var next = &self.first;
        for (self.others.items) |b| if (b != buffer) {
            next = b;
        };
        // with no memory it stays as it is, with no handle
        self.activate(gpa, next) catch return;
    }
    for (self.others.items, 0..) |b, i| if (b == buffer) {
        _ = self.others.orderedRemove(i);
        break;
    };
    free(gpa, buffer.screen);
    gpa.destroy(buffer);
}

/// Gives the screens that are not shown the terminal's size.
pub fn resize(self: *Buffers, columns: u16, rows: u16) Allocator.Error!void {
    if (self.active != Buffer.main) try self.first.screen.resize(columns, rows);
    for (self.others.items) |b| if (b.number != self.active) try b.screen.resize(columns, rows);
}
