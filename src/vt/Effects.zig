//! What a terminal's output asks of its host, as libghostty-vt's callbacks
//! report it while it reads (`terminal.h`, the `GHOSTTY_TERMINAL_OPT_*`
//! callbacks): answers to write to the program, the bell, a new title; and
//! what a `Screen` keeps of the library's beside its terminal: the lines
//! read, the key and mouse encoders, and the iterator over changed rows.
//! It lives on the heap, where the callbacks and the library's allocator
//! are found, while the `Screen` that holds it may move.

const std = @import("std");
const rstd = @import("rstd");
const ghostty = @import("ghostty.zig");
const keys_mod = rstd.vt.keys;
const mouse_mod = rstd.vt.mouse;
const Lines = @import("Lines.zig");
const Follower = rstd.vt.replay.Follower;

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
lines: Lines = .{},
keys: keys_mod.Encoder = .{},
mouse: mouse_mod.Encoder = .{},
/// Over the render state's rows, for those that changed.
rows: c.GhosttyRenderStateRowIterator = null,
/// Told of all that is done to the screen (`replay.zig`).
follower: ?Follower = null,
/// What a reset sets the two modes back to that a host sets for good.
autowrap: bool = true,
newline: bool = false,

pub fn create(gpa: std.mem.Allocator) ghostty.Error!*Effects {
    const e = try gpa.create(Effects);
    e.* = .{ .gpa = gpa };
    e.lib_gpa = ghostty.allocator(&e.gpa);
    errdefer e.destroy();
    e.keys = try .init(&e.lib_gpa);
    e.mouse = try .init(&e.lib_gpa);
    try ghostty.check(c.ghostty_render_state_row_iterator_new(&e.lib_gpa, &e.rows));
    return e;
}

pub fn destroy(self: *Effects) void {
    c.ghostty_render_state_row_iterator_free(self.rows);
    self.mouse.deinit();
    self.keys.deinit();
    self.lines.deinit(self.gpa);
    self.replies.deinit(self.gpa);
    self.gpa.destroy(self);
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
