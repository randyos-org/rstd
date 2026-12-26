//! What a console is beside its screen: its modes, code pages, title and
//! colors. What the screen has itself (`rstd.vt`) is not kept twice: the
//! cursor, the pen, wrapping and the title's text as sequences set them.
//! Used with the screen's lock held.
const std = @import("std");
const win32 = @import("win32");
const Screen = @import("../../../vt/Screen.zig");
const host = @import("../../../vt/host.zig");
const attributes = @import("attributes.zig");
const codepage = @import("codepage.zig");
const ctrl = @import("ctrl.zig");
const output = @import("output.zig");

const Console = @This();
const Buffer = @import("Buffer.zig");
const Buffers = @import("Buffers.zig");
const Aliases = @import("Aliases.zig");
const Clients = @import("Clients.zig");
const Histories = @import("Histories.zig");
const Input = @import("Input.zig");
const Object = @import("object.zig").Object;
const PseudoWindow = @import("PseudoWindow.zig");
const Rests = @import("Rests.zig");
const Allocator = std.mem.Allocator;
const console = win32.system.console;

gpa: Allocator,
/// The terminal's, which the active buffer is on.
screen: *Screen,
buffers: Buffers,
clients: Clients = .{},
rests: Rests = .{},
histories: Histories = .{},
aliases: Aliases = .{},
/// The event a program had sent, once the lock is let go: to a group, and to
/// a process not attached yet.
generated: ?struct { event: ctrl.Event, group: u32, process: ?u32 } = null,
input: Input,
output_page: u32,
/// Of the last handle opened.
serial: Object.Serial = 0,
colors: [16]u32 = attributes.colors,
/// Made once a program asks for it.
window: ?*PseudoWindow = null,
/// The title as a console function set it, while no sequence has set
/// another since (`title_count`).
title: std.ArrayList(u16) = .empty,
title_count: ?u64 = null,
/// The title of the console's first program.
first_title: std.ArrayList(u16) = .empty,

pub fn init(gpa: Allocator, screen: *Screen) Console {
    const page = codepage.default();
    host.set(screen, host.newline, true);
    return .{ .gpa = gpa, .screen = screen, .buffers = .init(screen), .input = .{ .gpa = gpa, .screen = screen, .page = page }, .output_page = page };
}

pub fn deinit(self: *Console, gpa: Allocator) void {
    if (self.window) |w| w.destroy(gpa);
    self.input.deinit();
    self.buffers.deinit(gpa);
    self.clients.deinit(gpa);
    self.rests.deinit(gpa);
    self.histories.deinit(gpa);
    self.aliases.deinit(gpa);
    self.title.deinit(gpa);
    self.first_title.deinit(gpa);
}

/// The buffer that a call's handle is one of; the active one for one of none.
pub fn bufferOf(self: *Console, object: ?Object) *Buffer {
    return self.buffers.of(if (object) |o| o.buffer else self.buffers.active);
}

/// Writes text (UTF-8, whole characters).
pub fn write(self: *Console, buffer: *Buffer, text: []const u8) void {
    const screen = buffer.screen;
    const titles = screen.title_count;
    output.write(screen, buffer.output_modes, self.output_page, text);
    if (screen == self.screen) return;
    // these are not the buffer's
    if (screen.title_count != titles) host.setTitle(self.screen, screen.title());
    if (screen.bell) self.screen.bell = true;
    screen.bell = false;
}

/// What a screen answered, the terminal's or a buffer's of its own.
pub fn takeReplies(self: *Console, out: *[Screen.max_replies]u8) []const u8 {
    const replies = self.screen.takeReplies(out);
    if (replies.len != 0) return replies;
    for (self.buffers.others.items) |b| {
        const more = b.screen.takeReplies(out);
        if (more.len != 0) return more;
    }
    return self.buffers.first.screen.takeReplies(out);
}

pub fn setTitle(self: *Console, gpa: Allocator, title: []const u16) Allocator.Error!void {
    const text = try std.unicode.wtf16LeToWtf8Alloc(gpa, title);
    defer gpa.free(text);
    try self.title.resize(gpa, title.len);
    @memcpy(self.title.items, title);
    host.setTitle(self.screen, text);
    self.title_count = self.screen.title_count;
}

/// The title, or with `first` that of the console's first program; kept in
/// `self` until the next call.
pub fn titleNow(self: *Console, gpa: Allocator, first: bool) Allocator.Error![]const u16 {
    if (first) return self.first_title.items;
    if (self.title_count == self.screen.title_count) return self.title.items;
    const shown = self.screen.title();
    // a sequence that sets no title gives the first one back
    if (shown.len == 0) return self.first_title.items;
    try self.title.resize(gpa, shown.len);
    self.title.shrinkRetainingCapacity(std.unicode.wtf8ToWtf16Le(self.title.items, shown) catch 0);
    return self.title.items;
}

/// The first program's title, which the console has until one is set.
pub fn begin(self: *Console, gpa: Allocator, title: []const u16) Allocator.Error!void {
    try self.first_title.appendSlice(gpa, title);
    try self.setTitle(gpa, title);
}

pub fn size(self: *const Console) console.COORD {
    return .{ .X = coordinate(self.screen.columns), .Y = coordinate(self.screen.rows) };
}

pub fn coordinate(v: u16) i16 {
    return @intCast(@min(v, std.math.maxInt(i16)));
}
