//! The program that `server.zig`'s tests run in a console of `Server`, by
//! its argument:
//! - `output`: writes a line each through `WriteFile`, `WriteConsoleW` and
//!   `CONOUT$`, and asks for the window and the output mode
//! - `tree`: starts itself with `output` as any program does, in its console
//! - `ctrl`: waits for Ctrl+C and says so
//! - `flood`: writes until it no longer can, then ends with 9
//! - `probe NAME FILE`: runs one of `probe/`
//! - `member EVENT`: what the probe `ctrl` starts
//! - `leave`: what the probe `buffers` starts
//! - `lowly`: what the probe `low` starts
//! - `lines`: reads two lines, with half a second between them
//! - `close`: waits for the console to close, writes and ends with 12
const std = @import("std");
const win32 = @import("win32");
const starting = @import("probe/start.zig");

const console = win32.system.console;
const fs = win32.storage.file_system;
const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

/// What each wait gives up after, in milliseconds.
const patience = 10_000;

fn fail(code: u32) noreturn {
    kernel32.ExitProcess(code);
}

fn say(out: ?HANDLE, text: []const u8) void {
    var n: u32 = 0;
    if (kernel32.WriteFile(out, text.ptr, @intCast(text.len), &n, null) == 0 or n != text.len) fail(2);
}

var got_ctrl: ?HANDLE = null;

fn onCtrl(event: u32) callconv(.winapi) i32 {
    if (event == console.CTRL_C_EVENT) _ = kernel32.SetEvent(got_ctrl);
    return 1;
}

fn output(out: ?HANDLE) void {
    if (kernel32.SetConsoleOutputCP(65001) == 0) fail(12);
    say(out, "\x1b[2;3Hraw \u{E9}\r\n");
    const wide = L("wide \u{1F600}\u{20AC}|\r\n");
    var n: u32 = 0;
    // the first call ends between the halves of a surrogate pair
    if (kernel32.WriteConsoleW(out, @ptrCast(wide), 6, &n, null) == 0 or n != 6) fail(3);
    if (kernel32.WriteConsoleW(out, @ptrCast(wide[6..]), wide.len - 6, &n, null) == 0 or n != wide.len - 6) fail(3);
    const opened = kernel32.CreateFileW(L("CONOUT$"), @bitCast(@as(u32, 0xC0000000)), .{ .READ = 1, .WRITE = 1 }, null, fs.OPEN_EXISTING, .{}, null);
    if (opened == win32.foundation.INVALID_HANDLE_VALUE) fail(4);
    say(opened, "opened\r\n");
    _ = kernel32.CloseHandle(opened);
    if (kernel32.GetConsoleWindow() == null) fail(5);
    var mode: console.CONSOLE_MODE = undefined;
    if (kernel32.GetConsoleMode(out, &mode) == 0) fail(6);
}

fn tree(out: ?HANDLE) void {
    const code = starting.start(" output", .{}).wait(patience) orelse fail(8);
    if (code != 0) fail(code);
    say(out, "tree done\r\n");
}

fn ctrl(out: ?HANDLE) void {
    got_ctrl = kernel32.CreateEventW(null, 1, 0, null);
    // whether Ctrl+C is ignored is inherited, and may be from who ran the tests
    _ = kernel32.SetConsoleCtrlHandler(null, 0);
    if (kernel32.SetConsoleCtrlHandler(onCtrl, 1) == 0) fail(10);
    say(out, "ready\r\n");
    if (kernel32.WaitForSingleObject(got_ctrl, patience) != win32.foundation.WAIT_OBJECT_0) fail(11);
    say(out, "got Ctrl+C\r\n");
}

fn onClose(event: u32) callconv(.winapi) i32 {
    if (event != console.CTRL_CLOSE_EVENT) return 1;
    say(kernel32.GetStdHandle(console.STD_OUTPUT_HANDLE), "closing\r\n");
    fail(12);
}

fn closed(out: ?HANDLE) void {
    if (kernel32.SetConsoleCtrlHandler(onClose, 1) == 0) fail(10);
    say(out, "ready\r\n");
    kernel32.Sleep(patience);
    fail(11);
}

/// Reads as a shell does: a line, some work, a line.
fn lines(out: ?HANDLE) void {
    say(out, "ready\r\n");
    for (0..2) |i| {
        if (i > 0) kernel32.Sleep(500);
        var buf: [64]u8 = undefined;
        var n: u32 = 0;
        if (kernel32.ReadFile(kernel32.GetStdHandle(console.STD_INPUT_HANDLE), &buf, buf.len, &n, null) == 0) fail(13);
    }
}

/// Much text in one write: 128 KiB of lines.
fn bulk(out: ?HANDLE) void {
    const Text = struct {
        var lines: [1 << 20]u8 = undefined;
    };
    for (&Text.lines, 0..) |*b, i| b.* = if (i % 32 == 31) '\n' else 'x';
    say(out, &Text.lines);
}

fn leave(_: ?HANDLE) void {
    @import("probe/buffers.zig").leave();
}

fn flood(out: ?HANDLE) void {
    var n: u32 = 0;
    while (kernel32.WriteFile(out, "ready\r\n", 7, &n, null) != 0) {}
    fail(9);
}

const Report = @import("probe/Report.zig");

const probes = .{
    .{ "queries", @import("probe/queries.zig") },
    .{ "text", @import("probe/text.zig") },
    .{ "input", @import("probe/input.zig") },
    .{ "ctrl", @import("probe/ctrl.zig") },
    .{ "line", @import("probe/line.zig") },
    .{ "cells", @import("probe/cells.zig") },
    .{ "sizes", @import("probe/sizes.zig") },
    .{ "window", @import("probe/window.zig") },
    .{ "recall", @import("probe/recall.zig") },
    .{ "buffers", @import("probe/buffers.zig") },
    .{ "low", @import("probe/low.zig") },
};

var report: Report = undefined;

/// `probe NAME FILE`: runs a probe and writes what it found to the file.
fn probe(arguments: [:0]const u16) void {
    report = .{ .in = kernel32.GetStdHandle(console.STD_INPUT_HANDLE), .out = kernel32.GetStdHandle(console.STD_OUTPUT_HANDLE) };
    inline for (probes) |p| {
        const name = L(p[0] ++ " ");
        if (std.mem.startsWith(u16, arguments, name)) {
            p[1].run(&report);
            return report.save(arguments[name.len.. :0]);
        }
    }
    fail(1);
}

pub fn main() void {
    const line = std.mem.span(kernel32.GetCommandLineW() orelse return fail(1));
    const out = kernel32.GetStdHandle(console.STD_OUTPUT_HANDLE);
    if (std.mem.find(u16, line, L(" probe "))) |i| return probe(line[i + 7 ..]);
    if (std.mem.find(u16, line, L(" member "))) |i| return @import("probe/ctrl.zig").member(line[i + 8 ..]);
    const modes = .{ .{ L(" output"), &output }, .{ L(" tree"), &tree }, .{ L(" ctrl"), &ctrl }, .{ L(" flood"), &flood }, .{ L(" close"), &closed }, .{ L(" leave"), &leave }, .{ L(" bulk"), &bulk }, .{ L(" lines"), &lines }, .{ L(" lowly"), &@import("probe/low.zig").lowly } };
    inline for (modes) |m| {
        if (std.mem.endsWith(u16, line, m[0])) return m[1](out);
    }
    fail(1);
}
