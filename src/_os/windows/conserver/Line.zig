//! The line a program reads in line mode while it is edited, and its echo on
//! the screen. The pop-up windows of Windows' own (F2, F4, F7 and F9) are
//! left out. Learned from microsoft/terminal's
//! `src/host/readDataCooked.cpp`.
const std = @import("std");
const Screen = @import("../../../vt/Screen.zig");
const host = @import("../../../vt/host.zig");
const Aliases = @import("Aliases.zig");
const History = @import("History.zig");
const Input = @import("Input.zig");
const Layout = @import("Layout.zig");
const record = @import("record.zig");
const units = @import("units.zig");

const Line = @This();
const Buffer = @import("Buffer.zig");
const Allocator = std.mem.Allocator;
const vk = record.vk;

text: std.ArrayList(u16) = .empty,
/// The screen buffer it is on.
buffer: Buffer.Number = Buffer.main,
/// The unit the cursor is before.
cursor: usize = 0,
insert: bool,
/// Whose lines the keys bring back; none for a program without.
history: ?*History = null,
aliases: ?*Aliases = null,
/// The control characters that end the read, a bit each.
wakeup: u32 = 0,
/// Whether the screen no longer shows it as it is.
changed: bool = false,
/// Where the line starts on the screen, once there is something to show; its
/// row is above the screen for a line longer than that.
start: ?Start = null,
/// The first row it was ever at, as those above have scrolled away.
highest: i32 = 0,
/// The rows it took when last drawn, and where it ended.
drawn_rows: u32 = 0,
drawn_end: Layout.Point = .{},
layout: Layout = .{},

const Start = struct { column: u16, row: i32 };

pub const State = union(enum) {
    /// More is to come.
    editing,
    entered,
    /// A character of `wakeup` was typed, with what was held.
    woken: u32,
};

pub fn deinit(self: *Line, gpa: Allocator) void {
    self.text.deinit(gpa);
    self.layout.deinit(gpa);
}

/// Text that the program says it has just written before the cursor, to be
/// edited on.
pub fn begin(self: *Line, gpa: Allocator, screen: *Screen, text: []const u16) Allocator.Error!void {
    if (text.len == 0) return;
    try self.text.appendSlice(gpa, text);
    self.cursor = text.len;
    const at = host.cursor(screen);
    const width = screen.columns;
    const column = if (at.pending_wrap) width else at.column;
    // a wide character may leave the last column free, so there is no going
    // back from the end: the start whose end is the nearest
    const guess = (@as(usize, column) + width - text.len % width) % width;
    var best: usize = std.math.maxInt(usize);
    for (0..width) |i| {
        const from: u16 = @intCast((guess + i) % width);
        try self.layout.make(gpa, text, text.len, from, width);
        const end = if (at.pending_wrap) self.layout.end else self.layout.cursor;
        const off = @max(end.column, column) - @min(end.column, column);
        if (off >= best) continue;
        best = off;
        self.start = .{ .column = from, .row = @as(i32, at.row) - @as(i32, @intCast(end.row)) };
        self.drawn_rows = self.layout.rows();
        self.drawn_end = self.layout.end;
        if (off == 0) break;
    }
    if (self.start) |s| self.highest = s.row;
}

/// Takes what was typed, until the line is done or there is no more.
pub fn take(self: *Line, gpa: Allocator, in: *Input, screen: *Screen) Allocator.Error!State {
    while (in.nextChar(true)) |c| {
        const state = if (c.edits) blk: {
            try self.key(gpa, c.unit, c.state);
            break :blk .editing;
        } else try self.char(gpa, in, screen, c);
        if (state == .editing) continue;
        if (state == .entered) try self.show(gpa, in, screen);
        return state;
    }
    try self.show(gpa, in, screen);
    return .editing;
}

fn char(self: *Line, gpa: Allocator, in: *const Input, screen: *Screen, c: Input.Char) Allocator.Error!State {
    if (c.unit < ' ' and self.wakeup & @as(u32, 1) << @intCast(c.unit) != 0) {
        // what is after the cursor goes, and the character is not shown
        try self.replace(gpa, self.cursor, self.text.items.len, &.{});
        try self.show(gpa, in, screen);
        try self.replace(gpa, self.cursor, self.cursor, &.{c.unit});
        self.changed = false;
        return .{ .woken = c.state };
    }
    switch (c.unit) {
        '\r' => {
            self.move(self.text.items.len);
            return .entered;
        },
        0x08, 0x7F => if (in.modes.processed) {
            const from = if (c.unit == 0x7F) units.previousWord(self.text.items, self.cursor) else units.previous(self.text.items, self.cursor);
            try self.replace(gpa, from, self.cursor, &.{});
            return .editing;
        },
        else => {},
    }
    const to = if (self.insert) self.cursor else units.next(self.text.items, self.cursor);
    try self.replace(gpa, self.cursor, to, &.{c.unit});
    return .editing;
}

fn key(self: *Line, gpa: Allocator, code: u16, state: u32) Allocator.Error!void {
    const ctrl = state & record.any_ctrl != 0;
    const text = self.text.items;
    switch (code) {
        vk.escape => try self.replace(gpa, 0, text.len, &.{}),
        vk.home => {
            if (ctrl) try self.replace(gpa, 0, self.cursor, &.{});
            self.move(0);
        },
        vk.end => {
            if (ctrl) try self.replace(gpa, self.cursor, text.len, &.{});
            self.move(self.text.items.len);
        },
        vk.left => self.move(if (ctrl) units.previousWord(text, self.cursor) else units.previous(text, self.cursor)),
        vk.right, vk.f1 => if (self.cursor == text.len) try self.copyNext(gpa) else self.move(if (ctrl and code == vk.right) units.nextWord(text, self.cursor) else units.next(text, self.cursor)),
        vk.insert => self.insert = !self.insert,
        vk.delete => try self.replace(gpa, self.cursor, units.next(text, self.cursor), &.{}),
        vk.f1 + 5 => try self.replace(gpa, self.cursor, if (self.insert) self.cursor else units.next(text, self.cursor), &.{0x1A}),
        vk.f1 + 9 => if (self.aliases) |a| a.clearOfCmd(gpa),
        else => if (self.history) |h| try self.recall(gpa, h, code, state),
    }
}

/// The next character of the line brought back last, past as many as there
/// are here.
fn copyNext(self: *Line, gpa: Allocator) Allocator.Error!void {
    const line = (self.history orelse return).current();
    var i: usize = 0;
    var here: usize = 0;
    while (i < line.len and here < self.text.items.len) : (here = units.next(self.text.items, here)) i = units.next(line, i);
    if (i < line.len) try self.replace(gpa, self.cursor, self.cursor, line[i..units.next(line, i)]);
}

fn recall(self: *Line, gpa: Allocator, h: *History, code: u16, state: u32) Allocator.Error!void {
    const line = switch (code) {
        vk.up, vk.f1 + 4 => if (h.atFirst()) return else h.previous(),
        vk.down => if (h.atLast()) return else h.next(),
        vk.prior => if (h.atFirst()) return else h.go(0),
        vk.next => if (h.atLast()) return else h.go(std.math.maxInt(i32)),
        // the rest of the last one
        vk.f1 + 2 => {
            const line = h.current();
            if (line.len > self.cursor) try self.replace(gpa, self.cursor, self.text.items.len, line[self.cursor..]);
            return;
        },
        // the one that starts with what is before the cursor
        vk.f1 + 7 => {
            const cursor = self.cursor;
            const i = h.find(self.text.items[0..cursor], false) orelse return;
            try self.replace(gpa, 0, self.text.items.len, h.go(@intCast(i)));
            self.cursor = @min(cursor, self.text.items.len);
            return;
        },
        // the list of them is a pop-up window
        vk.f1 + 6 => return if (state & record.any_alt != 0) h.empty(gpa),
        else => return,
    };
    try self.replace(gpa, 0, self.text.items.len, line);
}

fn move(self: *Line, to: usize) void {
    if (self.cursor == to) return;
    self.cursor = to;
    self.changed = true;
}

fn replace(self: *Line, gpa: Allocator, from: usize, to: usize, with: []const u16) Allocator.Error!void {
    if (from == to and with.len == 0) return;
    try self.text.replaceRange(gpa, from, to - from, with);
    self.cursor = from + with.len;
    self.changed = true;
}

/// Draws the line where it starts, scrolling where it runs over the last
/// row. One longer than the screen shows the rows around the cursor.
pub fn show(self: *Line, gpa: Allocator, in: *const Input, screen: *Screen) Allocator.Error!void {
    if (!self.changed or !in.modes.echo) return;
    const at = self.start orelse blk: {
        // not before: a program may start to read and write its prompt after
        const c = host.cursor(screen);
        self.highest = c.row;
        break :blk Start{ .column = if (c.pending_wrap) screen.columns else c.column, .row = c.row };
    };
    const height: i32 = screen.rows;
    const l = &self.layout;
    try l.make(gpa, self.text.items, self.cursor, at.column, screen.columns);
    const rows: i32 = @intCast(l.rows());
    var top = at.row;
    if (top + rows > height or top < 0) top = @min(height - rows, @max(top, 0));
    const cursor_row: i32 = @intCast(l.cursor.row);
    if (top + cursor_row < 0) top = -cursor_row;
    if (screen.modes.insert) host.send(screen, "\x1b[4l");
    defer if (screen.modes.insert) host.send(screen, "\x1b[4h");
    if (top < self.highest) {
        host.setCursor(screen, 0, screen.rows - 1);
        for (0..@intCast(self.highest - top)) |_| host.put(screen, "\n");
        self.highest = top;
    }
    self.start = .{ .column = at.column, .row = top };
    self.draw(screen, top);
    self.drawn_rows = l.rows();
    self.drawn_end = l.end;
    self.changed = false;
}

fn draw(self: *Line, screen: *Screen, top: i32) void {
    const l = &self.layout;
    const height: i32 = screen.rows;
    const first: u32 = @intCast(@max(0, -top));
    const stop: u32 = @intCast(@min(@as(i32, @intCast(l.rows())), height - top));
    for (first..stop) |i| {
        const r: u32 = @intCast(i);
        const text = l.row(r);
        // a row goes on from the one before as text does, so that it is one
        // line to a later resize
        const goes_on = i != first and text.len != 0 and screen.modes.autowrap and host.cursor(screen).pending_wrap;
        if (!goes_on) {
            if (i != first and r <= l.end.row and !host.cursor(screen).pending_wrap) host.send(screen, "\x1b[K");
            host.setCursor(screen, if (r == 0) @min(self.startColumn(), screen.columns - 1) else 0, @intCast(top + @as(i32, @intCast(r))));
            // the prompt has scrolled away for good
            if (r == 0 and self.highest < 0 and self.startColumn() != 0) host.send(screen, "\x1b[1K");
        }
        host.put(screen, text);
    }
    self.erase(screen, top, stop);
    host.setCursor(screen, l.cursor.column, @intCast(top + @as(i32, @intCast(l.cursor.row))));
}

fn startColumn(self: *const Line) u16 {
    return if (self.start) |s| s.column else 0;
}

/// Erases what the line had after its end now.
fn erase(self: *Line, screen: *Screen, top: i32, stop: u32) void {
    const end = self.layout.end;
    const old = self.drawn_end;
    if (self.drawn_rows == 0) return;
    if (end.row < stop and end.column < screen.columns) {
        host.setCursor(screen, end.column, @intCast(top + @as(i32, @intCast(end.row))));
        if (old.row > end.row) {
            host.send(screen, "\x1b[K");
        } else if (old.row == end.row and old.column > end.column) {
            var buf: [16]u8 = undefined;
            host.send(screen, std.fmt.bufPrint(&buf, "\x1b[{d}X", .{old.column - end.column}) catch unreachable);
        }
    }
    for (end.row + 1..@max(self.drawn_rows, end.row + 1)) |r| {
        const y = top + @as(i32, @intCast(r));
        if (y < 0) continue;
        if (y >= screen.rows) break;
        host.setCursor(screen, 0, @intCast(y));
        host.send(screen, "\x1b[K");
    }
}

/// Before the screen's size changes: the cursor goes to the line's start,
/// which the screen keeps where the text there goes.
pub fn beforeResize(self: *Line, screen: *Screen) void {
    const at = self.start orelse return;
    host.setCursor(screen, @min(at.column, screen.columns - 1), @intCast(@max(0, at.row)));
}

pub fn afterResize(self: *Line, gpa: Allocator, in: *const Input, screen: *Screen) Allocator.Error!void {
    if (self.start == null) return;
    const c = host.cursor(screen);
    self.start = .{ .column = c.column, .row = c.row };
    self.highest = c.row;
    self.drawn_rows = 0;
    host.send(screen, "\x1b[J");
    self.changed = true;
    try self.show(gpa, in, screen);
}

test {
    if (@import("../../../vt/ghostty.zig").available) _ = @import("_test/line.zig");
}
