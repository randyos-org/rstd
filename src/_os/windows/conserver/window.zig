//! The console calls about a window, for a console that has none: the font,
//! full screen, the selection, the mouse's buttons and the window's handle.
//! Learned from microsoft/terminal's `src/host/getset.cpp`.
const std = @import("std");
const win32 = @import("win32");
const bodies = @import("bodies.zig");
const messages = @import("messages.zig");
const Console = @import("Console.zig");
const PseudoWindow = @import("PseudoWindow.zig");
const Request = @import("Request.zig");
const Wanted = @import("object.zig").Wanted;

const Status = messages.Status;

/// The one font there is, as Microsoft's host has it for a terminal, which
/// draws in its own: no other can be set.
const font: bodies.CurrentFont = .{
    .maximum_window = 0,
    .index = 0,
    .size = .{ .X = 0, .Y = 16 },
    .family = 4,
    .weight = 0,
    .face = face: {
        var face: [32]u16 = @splat(0);
        for ("Consolas", 0..) |c, i| face[i] = c;
        break :face face;
    },
};

pub fn getFontSize(request: *Request) Status {
    const status = Wanted.output_read.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.FontSize);
    if (body.index != 0) return .invalid_parameter;
    body.size = font.size;
    return .success;
}

/// The size in it is that of the largest window in cells where asked for
/// that window's.
pub fn getCurrentFont(console: *const Console, request: *Request) Status {
    const status = Wanted.output_read.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.CurrentFont);
    const maximum = body.maximum_window;
    body.* = font;
    body.maximum_window = maximum;
    if (maximum != 0) body.size = console.size();
    return .success;
}

pub fn setCurrentFont(request: *Request) Status {
    return Wanted.output_write.check(request.object());
}

pub fn getDisplayMode(request: *Request) Status {
    request.body(bodies.DisplayMode).flags = 0;
    return .success;
}

pub fn setDisplayMode(console: *const Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.SetDisplayMode);
    body.size = console.size();
    // full screen or a window, neither of which it is
    return if (body.flags & 3 == 0) .invalid_parameter else .success;
}

/// The terminal's selection is its own.
pub fn getSelectionInfo(request: *Request) Status {
    request.body(bodies.SelectionInfo).info = std.mem.zeroes(win32.system.console.CONSOLE_SELECTION_INFO);
    return .success;
}

pub fn getMouseInfo(request: *Request) Status {
    request.body(bodies.MouseInfo).buttons = @intCast(@max(0, win32.user32.GetSystemMetrics(.CMOUSEBUTTONS)));
    return .success;
}

pub fn getWindow(console: *Console, request: *Request) Status {
    if (console.window == null) console.window = PseudoWindow.create(console.gpa) catch null;
    request.body(bodies.Window).hwnd = if (console.window) |w| w.handle() else 0;
    return .success;
}
