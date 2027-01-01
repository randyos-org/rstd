//! The program the pseudo console's width test (`conpty.zig`) runs: on row
//! `i` it writes `[`, sample `i` (`conpty_samples.zig`) through
//! `WriteConsoleW` and the marker, asking its console's host where the
//! cursor is before the marker; then the same as UTF-8 through `WriteFile`
//! on the rows below; then the host's columns, in ASCII, one line per way.

const std = @import("std");
const win32 = @import("win32");
const samples = @import("conpty_samples.zig");

const console = win32.system.console;
const kernel32 = win32.kernel32;

fn fail() noreturn {
    std.process.exit(1);
}

fn at(out: win32.foundation.HANDLE, row: usize) void {
    if (kernel32.SetConsoleCursorPosition(out, .{ .X = 0, .Y = @intCast(row) }) == 0) fail();
}

fn column(out: win32.foundation.HANDLE) i16 {
    var info: console.CONSOLE_SCREEN_BUFFER_INFO = undefined;
    if (kernel32.GetConsoleScreenBufferInfo(out, &info) == 0) fail();
    return info.dwCursorPosition.X;
}

fn writeWide(out: win32.foundation.HANDLE, text: []const u16) void {
    if (kernel32.WriteConsoleW(out, @ptrCast(text.ptr), @intCast(text.len), null, null) == 0) fail();
}

fn writeUtf8(out: win32.foundation.HANDLE, text: []const u8) void {
    if (kernel32.WriteFile(out, text.ptr, @intCast(text.len), null, null) == 0) fail();
}

pub fn main() void {
    const out = kernel32.GetStdHandle(console.STD_OUTPUT_HANDLE);
    if (kernel32.SetConsoleOutputCP(65001) == 0) fail();
    var wide: [samples.all.len]i16 = undefined;
    var utf8: [samples.all.len]i16 = undefined;
    for (samples.all, 0..) |s, i| {
        var buf: [16]u16 = undefined;
        buf[0] = '[';
        var n: usize = 1;
        for (s.chars) |c| {
            if (c < 0x10000) {
                buf[n] = @intCast(c);
                n += 1;
            } else {
                buf[n] = @intCast(0xD800 + ((c - 0x10000) >> 10));
                buf[n + 1] = @intCast(0xDC00 + ((c - 0x10000) & 0x3FF));
                n += 2;
            }
        }
        at(out, i);
        writeWide(out, buf[0..n]);
        wide[i] = column(out);
        writeWide(out, &.{samples.marker});
    }
    for (samples.all, 0..) |s, i| {
        var buf: [32]u8 = undefined;
        buf[0] = '[';
        var n: usize = 1;
        for (s.chars) |c| n += std.unicode.utf8Encode(c, buf[n..]) catch fail();
        at(out, samples.all.len + i);
        writeUtf8(out, buf[0..n]);
        utf8[i] = column(out);
        writeUtf8(out, &.{samples.marker});
    }
    var line: [8 * samples.all.len]u8 = undefined;
    for ([_][]const i16{ &wide, &utf8 }, 0..) |cols, k| {
        var w: std.Io.Writer = .fixed(&line);
        for (cols) |c| w.print("{d} ", .{c}) catch fail();
        at(out, samples.report_row + k);
        writeUtf8(out, w.buffered());
    }
    at(out, samples.report_row + 2);
}
