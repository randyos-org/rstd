//! A probe of what a program at a low integrity level may do in the console
//! of one at a higher level.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");
const starting = @import("start.zig");

const console = win32.system.console;
const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const names = [_][]const u8{ "read a rectangle", "read text", "read attributes", "write input", "add a macro", "read the history", "write", "fill", "peek at the input", "the modes" };

/// ` lowly`: tries each and ends with a bit for each that is allowed.
pub fn lowly(out: ?HANDLE) void {
    const in = kernel32.GetStdHandle(console.STD_INPUT_HANDLE);
    const at: console.COORD = .{ .X = 0, .Y = 0 };
    var n: u32 = 0;
    var units: [8]u16 = undefined;
    var infos: [8]console.CHAR_INFO = undefined;
    var rect: console.SMALL_RECT = .{ .Left = 0, .Top = 0, .Right = 7, .Bottom = 0 };
    var records: [1]console.INPUT_RECORD = undefined;
    const focus: console.INPUT_RECORD = .{ .EventType = console.FOCUS_EVENT, .Event = .{ .FocusEvent = .{ .bSetFocus = 1 } } };
    var mode: console.CONSOLE_MODE = .{};
    const allowed = [names.len]bool{
        kernel32.ReadConsoleOutputW(out, @ptrCast(&infos), .{ .X = 8, .Y = 1 }, at, &rect) != 0,
        kernel32.ReadConsoleOutputCharacterW(out, @ptrCast(&units), units.len, at, &n) != 0,
        kernel32.ReadConsoleOutputAttribute(out, @ptrCast(&units), units.len, at, &n) != 0,
        kernel32.WriteConsoleInputW(in, @ptrCast(&focus), 1, &n) != 0,
        kernel32.AddConsoleAliasW(@constCast(L("low")), @constCast(L("macro")), @constCast(L("a.exe"))) != 0,
        kernel32.GetConsoleCommandHistoryW(@ptrCast(&units), @sizeOf(@TypeOf(units)), @constCast(L("a.exe"))) != 0 or kernel32.GetLastError() != .ERROR_ACCESS_DENIED,
        kernel32.WriteConsoleW(out, @ptrCast(L("low")), 3, &n, null) != 0,
        kernel32.FillConsoleOutputCharacterW(out, '=', 3, .{ .X = 0, .Y = 1 }, &n) != 0,
        kernel32.PeekConsoleInputW(in, &records, 1, &n) != 0,
        kernel32.GetConsoleMode(out, &mode) != 0,
    };
    var code: u32 = 0;
    for (allowed, 0..) |a, i| code |= @as(u32, @intFromBool(a)) << @intCast(i);
    kernel32.ExitProcess(code);
}

pub fn run(r: *Report) void {
    r.mode(7);
    r.write("secret\r\n");
    for ([_]bool{ false, true }) |low| {
        r.line("{s} level", .{if (low) "a low" else "its own"});
        const code = starting.start(" lowly", .{ .low = low }).wait(10_000) orelse return r.line("  goes on", .{});
        for (names, 0..) |name, i| r.line("  {s}: {}", .{ name, code >> @intCast(i) & 1 != 0 });
    }
}
