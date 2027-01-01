//! Probes of further screen buffers: what a new one is, that each keeps its
//! own, and what is shown.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");

const starting = @import("start.zig");

const console = win32.system.console;
const foundation = win32.foundation;
const fs = win32.storage.file_system;
const kernel32 = win32.kernel32;
const HANDLE = foundation.HANDLE;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const all: u32 = 0xC0000000;

fn create(access: u32) ?HANDLE {
    const h = kernel32.CreateConsoleScreenBuffer(access, 3, null, console.CONSOLE_TEXTMODE_BUFFER, null);
    return if (h == foundation.INVALID_HANDLE_VALUE) null else h;
}

fn conout() ?HANDLE {
    const h = kernel32.CreateFileW(L("CONOUT$"), @bitCast(all), .{ .READ = 1, .WRITE = 1 }, null, fs.OPEN_EXISTING, .{}, null);
    return if (h == foundation.INVALID_HANDLE_VALUE) null else h;
}

fn say(h: ?HANDLE, text: []const u8) void {
    var n: u32 = 0;
    _ = kernel32.WriteFile(h, text.ptr, @intCast(text.len), &n, null);
}

fn look(r: *Report, name: []const u8, h: ?HANDLE) void {
    r.line("{s}", .{name});
    var i = std.mem.zeroes(console.CONSOLE_SCREEN_BUFFER_INFOEX);
    i.cbSize = @sizeOf(@TypeOf(i));
    if (!r.result("  info", kernel32.GetConsoleScreenBufferInfoEx(h, &i))) return;
    r.line("  size {d}x{d} at {d},{d} window {any} looks {x} {x}", .{ i.dwSize.X, i.dwSize.Y, i.dwCursorPosition.X, i.dwCursorPosition.Y, i.srWindow, @as(u16, @bitCast(i.wAttributes)), i.wPopupAttributes });
    var mode: console.CONSOLE_MODE = .{};
    _ = kernel32.GetConsoleMode(h, &mode);
    var cursor = std.mem.zeroes(console.CONSOLE_CURSOR_INFO);
    _ = kernel32.GetConsoleCursorInfo(h, &cursor);
    r.line("  mode {x} cursor {d} {d}", .{ @as(u32, @bitCast(mode)), cursor.dwSize, cursor.bVisible });
    for ([_]i16{ 0, 1, i.dwSize.Y - 1 }) |y| {
        var text: [12]u16 = undefined;
        var looks: [12]u16 = undefined;
        var n: u32 = 0;
        _ = kernel32.ReadConsoleOutputCharacterW(h, @ptrCast(&text), text.len, .{ .X = 0, .Y = y }, &n);
        r.text("  row", text[0..n]);
        _ = kernel32.ReadConsoleOutputAttribute(h, @ptrCast(&looks), looks.len, .{ .X = 0, .Y = y }, &n);
        r.line("  looks {any}", .{looks[0..n]});
    }
}

fn show(r: *Report, name: []const u8, h: ?HANDLE) void {
    r.line("show {s}", .{name});
    r.check("  shown", kernel32.SetConsoleActiveScreenBuffer(h));
}

/// What the probe starts: a program that ends without closing the buffer it
/// shows.
pub fn leave() void {
    const h = create(all);
    _ = kernel32.SetConsoleActiveScreenBuffer(h);
    say(h, "left");
    kernel32.ExitProcess(0);
}

pub fn run(r: *Report) void {
    say(r.out, "\x1b[2J\x1b[Hfirst\r\nin \x1b[32mgreen\x1b[2;4H");
    const mode: u32 = 7;
    r.mode(mode);
    r.check("bad flags", @intFromBool(kernel32.CreateConsoleScreenBuffer(all, 3, null, 4, null) != foundation.INVALID_HANDLE_VALUE));
    const one = create(all);
    look(r, "a new one", one);
    look(r, "the first", r.out);
    say(one, "one\r\n\x1b[?25l\x1b[31mred");
    _ = kernel32.SetConsoleTitleW(L("the title"));
    look(r, "written", one);
    look(r, "the first after it", r.out);
    const same = conout();
    look(r, "CONOUT$ before", same);
    _ = kernel32.CloseHandle(same);

    show(r, "one", one);
    show(r, "one again", one);
    const active = conout();
    look(r, "CONOUT$ after", active);
    say(r.out, "behind");
    say(active, "\r\nthird");
    look(r, "the first behind", r.out);
    look(r, "one", one);

    const two = create(all);
    look(r, "another", two);
    _ = kernel32.SetConsoleTextAttribute(two, @bitCast(@as(u16, 0x1E)));
    say(two, "two");
    show(r, "two", two);
    // its handles are closed, so that the one before is shown
    _ = kernel32.CloseHandle(two);
    const back = conout();
    look(r, "after two", back);
    _ = kernel32.CloseHandle(back);

    show(r, "first", r.out);
    look(r, "the first again", r.out);
    _ = kernel32.CloseHandle(active);
    look(r, "one, not shown", one);
    const reads = create(0x80000000);
    show(r, "one only read", reads);
    r.check("cursor with it", kernel32.SetConsoleCursorPosition(reads, .{ .X = 1, .Y = 1 }));
    show(r, "the input", r.in);
    show(r, "one", one);
    say(one, " again");
    _ = kernel32.CloseHandle(one);
    const last = conout();
    look(r, "after one", last);
    say(last, "!");
    _ = starting.start(" leave", .{}).wait(10_000);
    const after = conout();
    look(r, "after one that left its own", after);
    say(after, "?");
}
