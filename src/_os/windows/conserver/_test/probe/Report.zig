//! What a probe found, a line each, for the test to compare between hosts:
//! kept in memory and written to a file at the end, since the console is
//! what is probed.
const std = @import("std");
const win32 = @import("win32");

const Report = @This();
const console = win32.system.console;
const fs = win32.storage.file_system;
const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;

/// The console's own handles.
in: ?HANDLE,
out: ?HANDLE,
buf: [256 * 1024]u8 = undefined,
len: usize = 0,

pub fn line(self: *Report, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(self.buf[self.len..], fmt ++ "\n", args) catch kernel32.ExitProcess(20);
    self.len += s.len;
}

/// What a console function gave back, and its error where it failed.
pub fn result(self: *Report, name: []const u8, ok: i32) bool {
    const err = kernel32.GetLastError();
    if (ok != 0) self.line("{s}: ok", .{name}) else self.line("{s}: error {d}", .{ name, @backingInt(err) });
    return ok != 0;
}

pub fn check(self: *Report, name: []const u8, ok: i32) void {
    _ = self.result(name, ok);
}

/// Units as text, those past ASCII and controls by number.
pub fn text(self: *Report, name: []const u8, units: []const u16) void {
    var s: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&s);
    for (units) |u| {
        if (u >= 0x20 and u < 0x7F) w.writeByte(@intCast(u)) catch break else w.print("<{x}>", .{u}) catch break;
    }
    self.line("{s}: {d} [{s}]", .{ name, units.len, w.buffered() });
}

pub fn write(self: *Report, s: []const u8) void {
    var n: u32 = 0;
    if (kernel32.WriteFile(self.out, s.ptr, @intCast(s.len), &n, null) == 0 or n != s.len) kernel32.ExitProcess(21);
}

pub fn mode(self: *Report, value: u32) void {
    if (kernel32.SetConsoleMode(self.out, @bitCast(value)) == 0) kernel32.ExitProcess(22);
}

pub fn cursor(self: *Report, name: []const u8) void {
    var info: console.CONSOLE_SCREEN_BUFFER_INFO = undefined;
    if (!(kernel32.GetConsoleScreenBufferInfo(self.out, &info) != 0)) return self.line("{s}: no cursor", .{name});
    self.line("{s}: at {d},{d}", .{ name, info.dwCursorPosition.X, info.dwCursorPosition.Y });
}

pub fn save(self: *Report, path: [*:0]const u16) void {
    const file = kernel32.CreateFileW(path, @bitCast(@as(u32, 0x40000000)), .{}, null, fs.CREATE_ALWAYS, .{}, null);
    var n: u32 = 0;
    if (kernel32.WriteFile(file, &self.buf, @intCast(self.len), &n, null) == 0) kernel32.ExitProcess(23);
    _ = kernel32.CloseHandle(file);
}
