//! Ctrl+C and its like, for the programs of a console this process serves:
//! user32's `ConsoleControl`, which has no documentation; its command and
//! structure are those of microsoft/terminal's
//! `src/interactivity/win32/ConsoleControl.cpp` and `.hpp` (the commit in
//! `upstream.txt`). Windows takes the command only from the process that
//! opened the console's server (microsoft/terminal#10415).
const std = @import("std");
const win32 = @import("win32");

const kernel32 = win32.kernel32;

/// What the program's handler is given (`CTRL_C_EVENT` and its like).
pub const Event = enum(u32) {
    c = 0,
    @"break" = 1,
    close = 2,
};

/// `CONSOLEENDTASK`.
const EndTask = extern struct {
    process_id: usize,
    window: ?win32.foundation.HWND = null,
    event: Event,
    /// `CONSOLE_CTRL_C_FLAG` and its like.
    flags: u32,
};

/// `ControlType::ConsoleEndTask`.
const end_task = 7;

const ConsoleControl = *const fn (command: u32, information: *anyopaque, size: u32) callconv(.winapi) std.os.windows.NTSTATUS;

/// Has Windows call the handlers of the process `id` with `event`; a process
/// with none ends. False if Windows refused it, as for a process that has
/// ended.
pub fn send(id: u32, event: Event) bool {
    // loaded once per process by Windows; never let go
    const user32 = kernel32.LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("user32.dll"), null, .{ .LOAD_LIBRARY_SEARCH_SYSTEM32 = 1 }) orelse return false;
    const consoleControl: ConsoleControl = @ptrCast(kernel32.GetProcAddress(user32, "ConsoleControl") orelse return false);
    var task: EndTask = .{ .process_id = id, .event = event, .flags = switch (event) {
        .c => 1,
        .@"break" => 2,
        .close => 4,
    } };
    return consoleControl(end_task, &task, @sizeOf(EndTask)) == .SUCCESS;
}
