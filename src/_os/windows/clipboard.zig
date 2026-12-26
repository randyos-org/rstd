//! Text on the clipboard, as UTF-8 with `\n` line ends. Windows keeps it as
//! UTF-16 with `\r\n`, which is what other programs paste.
const std = @import("std");
const win32 = @import("win32");

const kernel32 = win32.kernel32;
const user32 = win32.user32;

const unicode_text = @backingInt(win32.system.ole.CF_UNICODETEXT);

pub const SetError = error{ InvalidUtf8, ClipboardBusy, SetFailed, OutOfMemory };
pub const GetError = error{ InvalidUtf16, ClipboardBusy, OutOfMemory };

/// Puts `text` on the clipboard, in place of what it held. `owner` is the
/// window that takes the clipboard, or null for the program's task.
pub fn setText(gpa: std.mem.Allocator, owner: ?win32.foundation.HWND, text: []const u8) SetError!void {
    const wide = try toWindows(gpa, text);
    defer gpa.free(wide);
    const bytes = (wide.len + 1) * @sizeOf(u16);
    const memory = kernel32.GlobalAlloc(.{ .MEM_MOVEABLE = 1 }, bytes);
    if (memory == 0) return error.OutOfMemory;
    // the clipboard owns the memory once it takes it
    var taken = false;
    defer if (!taken) {
        _ = kernel32.GlobalFree(memory);
    };
    const locked = kernel32.GlobalLock(memory) orelse return error.OutOfMemory;
    const into: [*]u16 = @ptrCast(@alignCast(locked));
    @memcpy(into[0 .. wide.len + 1], wide[0 .. wide.len + 1]);
    _ = kernel32.GlobalUnlock(memory);
    if (user32.OpenClipboard(owner) == 0) return error.ClipboardBusy;
    defer _ = user32.CloseClipboard();
    if (user32.EmptyClipboard() == 0) return error.SetFailed;
    if (user32.SetClipboardData(unicode_text, @ptrFromInt(@as(usize, @bitCast(memory)))) == null) return error.SetFailed;
    taken = true;
}

/// Whether the clipboard holds text
pub fn hasText() bool {
    return user32.IsClipboardFormatAvailable(unicode_text) != 0;
}

/// The clipboard's text, allocated with `gpa`; null when it holds none
pub fn getText(gpa: std.mem.Allocator, owner: ?win32.foundation.HWND) GetError!?[]u8 {
    if (!hasText()) return null;
    if (user32.OpenClipboard(owner) == 0) return error.ClipboardBusy;
    defer _ = user32.CloseClipboard();
    const handle = user32.GetClipboardData(unicode_text) orelse return null;
    const memory: isize = @bitCast(@intFromPtr(handle));
    const locked = kernel32.GlobalLock(memory) orelse return null;
    defer _ = kernel32.GlobalUnlock(memory);
    const units: [*]const u16 = @ptrCast(@alignCast(locked));
    const most = kernel32.GlobalSize(memory) / @sizeOf(u16);
    const len = std.mem.findScalar(u16, units[0..most], 0) orelse most;
    return try fromWindows(gpa, units[0..len]);
}

/// `text` as the clipboard holds it: UTF-16, each `\n` written `\r\n`
pub fn toWindows(gpa: std.mem.Allocator, text: []const u8) error{ InvalidUtf8, OutOfMemory }![:0]u16 {
    const breaks = std.mem.count(u8, text, "\n") - std.mem.count(u8, text, "\r\n");
    const crlf = try gpa.alloc(u8, text.len + breaks);
    defer gpa.free(crlf);
    var n: usize = 0;
    for (text, 0..) |c, i| {
        if (c == '\n' and (i == 0 or text[i - 1] != '\r')) {
            crlf[n] = '\r';
            n += 1;
        }
        crlf[n] = c;
        n += 1;
    }
    return std.unicode.utf8ToUtf16LeAllocZ(gpa, crlf[0..n]);
}

/// The clipboard's UTF-16 as UTF-8, each `\r\n` read as `\n`
pub fn fromWindows(gpa: std.mem.Allocator, units: []const u16) error{ InvalidUtf16, OutOfMemory }![]u8 {
    const utf8 = std.unicode.utf16LeToUtf8Alloc(gpa, units) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidUtf16,
    };
    var n: usize = 0;
    for (utf8, 0..) |c, i| {
        if (c == '\r' and i + 1 < utf8.len and utf8[i + 1] == '\n') continue;
        utf8[n] = c;
        n += 1;
    }
    if (n == utf8.len) return utf8;
    errdefer gpa.free(utf8);
    return gpa.realloc(utf8, n);
}

test {
    _ = @import("_test/clipboard.zig");
}
