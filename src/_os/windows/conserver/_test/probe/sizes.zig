//! Probes of the sizes a program asks for: which could be.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");

const console = win32.system.console;
const kernel32 = win32.kernel32;

pub fn run(r: *Report) void {
    r.mode(7);
    for ([_][2]i16{ .{ 40, 10 }, .{ 39, 10 }, .{ 40, 9 }, .{ 0, 0 }, .{ -5, 10 }, .{ 32767, 10 }, .{ 40, 32767 } }) |s| {
        r.line("buffer {d}x{d}", .{ s[0], s[1] });
        r.check("  set", kernel32.SetConsoleScreenBufferSize(r.out, .{ .X = s[0], .Y = s[1] }));
    }
    for ([_][5]i16{ .{ 1, 0, 0, 39, 9 }, .{ 0, 0, 0, 0, 0 }, .{ 1, 5, 0, 4, 9 }, .{ 1, 0, 5, 39, 4 }, .{ 0, 0, 1, 0, 0 } }) |w| {
        const window: console.SMALL_RECT = .{ .Left = w[1], .Top = w[2], .Right = w[3], .Bottom = w[4] };
        r.line("window {any}", .{w});
        r.check("  set", kernel32.SetConsoleWindowInfo(r.out, w[0], &window));
    }
    // no other size, but another look
    var i = std.mem.zeroes(console.CONSOLE_SCREEN_BUFFER_INFOEX);
    i.cbSize = @sizeOf(@TypeOf(i));
    _ = kernel32.GetConsoleScreenBufferInfoEx(r.out, &i);
    i.srWindow.Right += 1;
    i.srWindow.Bottom += 1;
    i.wAttributes = @bitCast(@as(u16, 0x2E));
    i.wPopupAttributes = 0x4F;
    i.ColorTable[3] = @bitCast(@as(u32, 0x123456));
    r.check("all set", kernel32.SetConsoleScreenBufferInfoEx(r.out, &i));
    i.dwSize.X = 0;
    r.check("all set for no width", kernel32.SetConsoleScreenBufferInfoEx(r.out, &i));
    r.check("got", kernel32.GetConsoleScreenBufferInfoEx(r.out, &i));
    r.line("  size {d}x{d} window {any} looks {x} {x} color {x}", .{ i.dwSize.X, i.dwSize.Y, i.srWindow, @as(u16, @bitCast(i.wAttributes)), i.wPopupAttributes, @as(u32, @bitCast(i.ColorTable[3])) });
    r.write("in its look");
}
