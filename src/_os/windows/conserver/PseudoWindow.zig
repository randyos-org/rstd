//! A window that is never shown, for programs that take one without a window
//! for one without a console, or that give the console's as the owner of
//! their own. Learned from microsoft/terminal's
//! `src/interactivity/base/InteractivityFactory.cpp`.
const std = @import("std");
const win32 = @import("win32");

const PseudoWindow = @This();
const Allocator = std.mem.Allocator;
const wm = win32.ui.windows_and_messaging;
const foundation = win32.foundation;
const kernel32 = win32.kernel32;
const user32 = win32.user32;

/// As Microsoft's host has it, by which a program may look for it.
const class_name = std.unicode.utf8ToUtf16LeStringLiteral("PseudoConsoleWindow");

thread: std.Thread,
/// Its thread's, which answers what is sent to it.
id: u32 = 0,
hwnd: ?foundation.HWND = null,
/// Set once `id` and `hwnd` are.
made: foundation.HANDLE,

pub fn create(gpa: Allocator) (Allocator.Error || error{CannotCreate})!*PseudoWindow {
    const self = try gpa.create(PseudoWindow);
    errdefer gpa.destroy(self);
    const made = kernel32.CreateEventW(null, 1, 0, null) orelse return error.CannotCreate;
    errdefer _ = kernel32.CloseHandle(made);
    self.* = .{ .thread = undefined, .made = made };
    self.thread = std.Thread.spawn(.{}, serve, .{self}) catch return error.CannotCreate;
    _ = kernel32.WaitForSingleObject(made, win32.system.windows_programming.INFINITE);
    return self;
}

pub fn destroy(self: *PseudoWindow, gpa: Allocator) void {
    _ = user32.PostThreadMessageW(self.id, wm.WM_QUIT, 0, 0);
    self.thread.join();
    _ = kernel32.CloseHandle(self.made);
    gpa.destroy(self);
}

pub fn handle(self: *const PseudoWindow) usize {
    return if (self.hwnd) |h| @intFromPtr(h) else 0;
}

fn serve(self: *PseudoWindow) void {
    const module = kernel32.GetModuleHandleW(null);
    var class = std.mem.zeroes(wm.WNDCLASSEXW);
    class.cbSize = @sizeOf(wm.WNDCLASSEXW);
    class.lpfnWndProc = procedure;
    class.hInstance = module;
    class.lpszClassName = class_name;
    // there may be one from another console
    _ = user32.RegisterClassExW(&class);
    // neither for messages alone nor without `POPUP`: programs take those ill
    self.hwnd = user32.CreateWindowExW(.{ .TOOLWINDOW = 1, .NOACTIVATE = 1, .NOREDIRECTIONBITMAP = 1 }, class_name, null, .{ .POPUP = 1 }, 0, 0, 0, 0, null, null, module, null);
    self.id = kernel32.GetCurrentThreadId();
    var message: wm.MSG = undefined;
    // makes the queue that the last message comes to
    _ = user32.PeekMessageW(&message, null, 0, 0, .{});
    _ = kernel32.SetEvent(self.made);
    while (user32.GetMessageW(&message, null, 0, 0) > 0) _ = user32.DispatchMessageW(&message);
    if (self.hwnd) |h| _ = user32.DestroyWindow(h);
}

/// A program may ask for it to be shown or hidden; there is nothing to see.
fn procedure(hwnd: foundation.HWND, message: u32, w: usize, l: isize) callconv(.winapi) isize {
    return user32.DefWindowProcW(hwnd, message, w, l);
}
