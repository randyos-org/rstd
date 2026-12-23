//! What a terminal's output asks of its host, as libghostty-vt's callbacks
//! report it while it reads (`terminal.h`, the `GHOSTTY_TERMINAL_OPT_*`
//! callbacks): answers to write to the program, the bell, a new title; and
//! the lines a `Screen` has read from the terminal since its last change.
//! It lives on the heap, where the callbacks find it, while the `Screen`
//! that holds it may move.

const std = @import("std");
const ghostty = @import("ghostty.zig");
const Cell = @import("cell.zig").Cell;

const c = ghostty.c;
const Effects = @This();

gpa: std.mem.Allocator,
/// The library's allocator, `gpa` as the library takes it.
lib_gpa: c.GhosttyAllocator = undefined,
replies: std.ArrayList(u8) = .empty,
/// Set when a reply would not fit in memory; the reply is dropped.
failed: bool = false,
bell: bool = false,
title_changed: bool = false,
/// The lines read since the screen last changed, by their index; null
/// where one has not been read.
lines: std.ArrayList(?[]Cell) = .empty,
/// The screen's change count the lines were read at.
lines_version: u64 = 0,

pub fn create(gpa: std.mem.Allocator) std.mem.Allocator.Error!*Effects {
    const e = try gpa.create(Effects);
    e.* = .{ .gpa = gpa };
    e.lib_gpa = ghostty.allocator(&e.gpa);
    return e;
}

pub fn destroy(self: *Effects) void {
    self.dropLines();
    self.lines.deinit(self.gpa);
    self.replies.deinit(self.gpa);
    self.gpa.destroy(self);
}

/// Forgets the lines read.
pub fn dropLines(self: *Effects) void {
    for (self.lines.items) |l| if (l) |cells| self.gpa.free(cells);
    self.lines.clearRetainingCapacity();
}

/// Sets the callbacks of `t`, which report to `self`.
pub fn attach(self: *Effects, t: c.GhosttyTerminal) ghostty.Error!void {
    try ghostty.check(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_USERDATA, self));
    try ghostty.check(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_WRITE_PTY, @ptrCast(&writePty)));
    try ghostty.check(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_BELL, @ptrCast(&bellRang)));
    try ghostty.check(c.ghostty_terminal_set(t, c.GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, @ptrCast(&titleChanged)));
}

fn of(userdata: ?*anyopaque) *Effects {
    // zwanzig-disable-next-line optional-unwrap -- `attach` always sets the user data
    return @ptrCast(@alignCast(userdata.?));
}

fn writePty(_: c.GhosttyTerminal, userdata: ?*anyopaque, data: [*c]const u8, len: usize) callconv(.c) void {
    const self = of(userdata);
    if (len == 0) return;
    self.replies.appendSlice(self.gpa, data[0..len]) catch {
        self.failed = true;
    };
}

fn bellRang(_: c.GhosttyTerminal, userdata: ?*anyopaque) callconv(.c) void {
    of(userdata).bell = true;
}

fn titleChanged(_: c.GhosttyTerminal, userdata: ?*anyopaque) callconv(.c) void {
    of(userdata).title_changed = true;
}
