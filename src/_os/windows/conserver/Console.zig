//! What a console is beside its screen: its modes, code pages, title and
//! colors. What the screen has itself (`rstd.vt`) is not kept twice: the
//! cursor, the pen, wrapping and the title's text as sequences set them.
//! Used with the screen's lock held.
const std = @import("std");
const win32 = @import("win32");
const Screen = @import("../../../vt/Screen.zig");
const host = @import("../../../vt/host.zig");
const sgr = @import("../../../vt/sgr.zig");
const attributes = @import("attributes.zig");
const codepage = @import("codepage.zig");
const ctrl = @import("ctrl.zig");
const output = @import("output.zig");

const Console = @This();
const Aliases = @import("Aliases.zig");
const Clients = @import("Clients.zig");
const Histories = @import("Histories.zig");
const Input = @import("Input.zig");
const PseudoWindow = @import("PseudoWindow.zig");
const Rests = @import("Rests.zig");
const Allocator = std.mem.Allocator;
const console = win32.system.console;

gpa: Allocator,
screen: *Screen,
clients: Clients = .{},
rests: Rests = .{},
histories: Histories = .{},
aliases: Aliases = .{},
/// The event a program had sent, once the lock is let go: to a group, and to
/// a process not attached yet.
generated: ?struct { event: ctrl.Event, group: u32, process: ?u32 } = null,
/// `ENABLE_PROCESSED_OUTPUT` and `ENABLE_VIRTUAL_TERMINAL_PROCESSING`; the
/// screen has the others.
output_modes: output.Modes = .{ .vt = true },
/// `ENABLE_LVB_GRID_WORLDWIDE`, which changes nothing here.
grid: bool = false,
input: Input,
output_page: u32,
/// The cursor's height in hundredths of a cell; the screen shows its own.
cursor_size: u32 = 25,
popup_attributes: u16 = attributes.default_popup,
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
    return .{ .gpa = gpa, .screen = screen, .input = .{ .gpa = gpa, .screen = screen, .page = page }, .output_page = page };
}

pub fn deinit(self: *Console, gpa: Allocator) void {
    if (self.window) |w| w.destroy(gpa);
    self.input.deinit();
    self.clients.deinit(gpa);
    self.rests.deinit(gpa);
    self.histories.deinit(gpa);
    self.aliases.deinit(gpa);
    self.title.deinit(gpa);
    self.first_title.deinit(gpa);
}

/// Writes text (UTF-8, whole characters).
pub fn write(self: *Console, text: []const u8) void {
    output.write(self.screen, self.output_modes, self.output_page, text);
}

const mode_processed: u32 = 0x1;
const mode_wrap: u32 = 0x2;
const mode_vt: u32 = 0x4;
const mode_no_auto_return: u32 = 0x8;
const mode_grid: u32 = 0x10;

pub fn outputMode(self: *const Console) u32 {
    var mode: u32 = 0;
    if (self.output_modes.processed) mode |= mode_processed;
    if (host.isSet(self.screen, host.autowrap)) mode |= mode_wrap;
    if (self.output_modes.vt) mode |= mode_vt;
    if (!host.isSet(self.screen, host.newline)) mode |= mode_no_auto_return;
    if (self.grid) mode |= mode_grid;
    return mode;
}

/// False for a mode there is not.
pub fn setOutputMode(self: *Console, mode: u32) bool {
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

pub fn setAttributes(self: *Console, value: u16) void {
    var buf: [sgr.max]u8 = undefined;
    host.send(self.screen, sgr.sequence(&buf, attributes.toStyle(value)));
}

pub fn setCursorVisible(self: *Console, visible: bool) void {
    if (self.screen.modes.cursor_visible != visible) host.send(self.screen, if (visible) "\x1b[?25h" else "\x1b[?25l");
}

pub fn size(self: *const Console) console.COORD {
    return .{ .X = coordinate(self.screen.columns), .Y = coordinate(self.screen.rows) };
}

pub fn coordinate(v: u16) i16 {
    return @intCast(@min(v, std.math.maxInt(i16)));
}
