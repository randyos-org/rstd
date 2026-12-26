//! Probes of modes, code pages, the cursor, attributes, sizes and titles,
//! and of where text leaves the cursor.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");

const console = win32.system.console;
const fs = win32.storage.file_system;
const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

pub fn run(r: *Report) void {
    outputModes(r);
    codePages(r);
    info(r);
    cursor(r);
    attributes(r);
    titles(r);
    handles(r);
}

fn outputModes(r: *Report) void {
    mode(r, "mode at first");
    for ([_]u32{ 0, 1, 2, 4, 5, 8, 16, 31, 32, 0x100 }) |m| {
        r.line("set {x}", .{m});
        r.check("  set", kernel32.SetConsoleMode(r.out, @bitCast(m)));
        mode(r, "  mode");
    }
    r.mode(7);
    // sequences that set what the modes say
    for ([_][]const u8{ "\x1b[?7l", "\x1b[?7h", "\x1b[20l", "\x1b[20h", "\x1b[20l\x1b[!p", "\x1b[20h" }) |s| {
        r.write(s);
        r.line("after {s}", .{s[1..]});
        mode(r, "  mode");
    }
    r.mode(7);
}

fn mode(r: *Report, name: []const u8) void {
    var m: console.CONSOLE_MODE = @bitCast(@as(u32, 0));
    if (r.result(name, kernel32.GetConsoleMode(r.out, &m))) r.line("  = {x}", .{@as(u32, @bitCast(m))});
}

fn codePages(r: *Report) void {
    r.line("code pages {d} {d}", .{ kernel32.GetConsoleCP(), kernel32.GetConsoleOutputCP() });
    for ([_]u32{ 1252, 932, 65001, 12345, 0 }) |p| {
        r.line("page {d}", .{p});
        r.check("  input", kernel32.SetConsoleCP(p));
        r.check("  output", kernel32.SetConsoleOutputCP(p));
        r.line("  now {d} {d}", .{ kernel32.GetConsoleCP(), kernel32.GetConsoleOutputCP() });
    }
    _ = kernel32.SetConsoleCP(437);
    _ = kernel32.SetConsoleOutputCP(437);
}

fn info(r: *Report) void {
    var i = std.mem.zeroes(console.CONSOLE_SCREEN_BUFFER_INFOEX);
    i.cbSize = @sizeOf(@TypeOf(i));
    if (!r.result("info", kernel32.GetConsoleScreenBufferInfoEx(r.out, &i))) return;
    r.line("  size {d}x{d} window {d},{d} to {d},{d} largest {d}x{d}", .{ i.dwSize.X, i.dwSize.Y, i.srWindow.Left, i.srWindow.Top, i.srWindow.Right, i.srWindow.Bottom, i.dwMaximumWindowSize.X, i.dwMaximumWindowSize.Y });
    r.line("  popup {x} full {d}", .{ i.wPopupAttributes, i.bFullscreenSupported });
    for (i.ColorTable) |c| r.line("  color {x}", .{@as(u32, @bitCast(c))});
}

fn cursor(r: *Report) void {
    for ([_][2]i32{ .{ 25, 1 }, .{ 0, 1 }, .{ 101, 1 }, .{ 100, 0 }, .{ 1, 0 }, .{ 50, 7 } }) |c| {
        const set: console.CONSOLE_CURSOR_INFO = .{ .dwSize = @bitCast(c[0]), .bVisible = c[1] };
        r.line("cursor {d} {d}", .{ c[0], c[1] });
        r.check("  set", kernel32.SetConsoleCursorInfo(r.out, &set));
        look(r);
    }
    r.write("\x1b[?25l");
    look(r);
    r.write("\x1b[?25h");
    look(r);
    for ([_][2]i16{ .{ 3, 4 }, .{ 39, 9 }, .{ 40, 0 }, .{ 0, 10 }, .{ -1, 0 }, .{ 0, -1 }, .{ 0, 0 } }) |p| {
        r.line("move {d},{d}", .{ p[0], p[1] });
        r.check("  set", kernel32.SetConsoleCursorPosition(r.out, .{ .X = p[0], .Y = p[1] }));
        r.cursor("  cursor");
    }
    // rows are counted from a scroll region's top by sequences alone
    r.write("\x1b[3;5r\x1b[?6h");
    r.check("in a region", kernel32.SetConsoleCursorPosition(r.out, .{ .X = 2, .Y = 7 }));
    r.cursor("  cursor");
    r.write("\x1b[?6l\x1b[r");
}

fn look(r: *Report) void {
    var c: console.CONSOLE_CURSOR_INFO = undefined;
    if (r.result("  get", kernel32.GetConsoleCursorInfo(r.out, &c))) r.line("  size {d} visible {d}", .{ c.dwSize, c.bVisible });
}

fn attributes(r: *Report) void {
    attribute(r, "at first");
    for ([_]u16{ 0x1E, 0x07, 0x0F, 0x70, 0xF1, 0x4007, 0x8007, 0xC01C, 0x0107, 0x2007, 0xFFFF }) |a| {
        r.line("attribute {x}", .{a});
        r.check("  set", kernel32.SetConsoleTextAttribute(r.out, @bitCast(a)));
        attribute(r, "  now");
    }
    const looks = [_][]const u8{
        "0",       "1",             "31",               "1;31",       "91",            "1;91",  "44",        "104;30", "4", "7", "0;1;7;4",
        "38;5;12", "38;5;1;48;5;4", "38;2;255;255;255", "48;2;0;0;0", "38;2;12;12;12", "39;49", "3;9;2;5;8",
    };
    for (looks) |s| {
        r.write("\x1b[0m\x1b[");
        r.write(s);
        r.write("m");
        r.line("look {s}", .{s});
        attribute(r, "  now");
    }
    r.write("\x1b[0m");
}

fn attribute(r: *Report, name: []const u8) void {
    var i: console.CONSOLE_SCREEN_BUFFER_INFO = undefined;
    if (kernel32.GetConsoleScreenBufferInfo(r.out, &i) == 0) return r.line("{s}: none", .{name});
    r.line("{s} {x}", .{ name, @as(u16, @bitCast(i.wAttributes)) });
}

fn titles(r: *Report) void {
    var wide: [600]u16 = undefined;
    var bytes: [600]u8 = undefined;
    // the first program's title is its path, which differs between runs
    r.line("first {}", .{kernel32.GetConsoleTitleW(@ptrCast(&wide), wide.len) == kernel32.GetConsoleOriginalTitleW(@ptrCast(&wide), wide.len)});
    r.check("set", kernel32.SetConsoleTitleW(L("caf\u{E9} \u{263A}")));
    for ([_]u32{ 600, 7, 6, 3, 1, 0 }) |n| {
        @memset(&wide, 0x23);
        @memset(&bytes, 0x23);
        const w = kernel32.GetConsoleTitleW(@ptrCast(&wide), n);
        r.line("title in {d}: {d}", .{ n, w });
        r.text("  units", wide[0..10]);
        const a = kernel32.GetConsoleTitleA(@ptrCast(&bytes), n);
        r.line("  bytes {d} {x}", .{ a, bytes[0..10] });
    }
    r.check("set by bytes", kernel32.SetConsoleTitleA("t\x82"));
    title(r);
    r.write("\x1b]0;by sequence\x07");
    title(r);
    r.check("set none", kernel32.SetConsoleTitleW(L("")));
    title(r);
    r.write("\x1b]2;again\x1b\\");
    title(r);
    r.write("\x1b]0;\x07");
    r.line("first again {}", .{kernel32.GetConsoleTitleW(@ptrCast(&wide), wide.len) == kernel32.GetConsoleOriginalTitleW(@ptrCast(&wide), wide.len)});
}

fn title(r: *Report) void {
    var wide: [600]u16 = undefined;
    r.text("title", wide[0..kernel32.GetConsoleTitleW(@ptrCast(&wide), wide.len)]);
}

/// Calls given handles of the other kind, none, and ones that may only read
/// or only write.
fn handles(r: *Report) void {
    const closed: ?HANDLE = @ptrFromInt(0x1234 * 4);
    const reads = open(L("CONOUT$"), 0x80000000);
    const writes = open(L("CONOUT$"), 0x40000000);
    const Named = struct { []const u8, ?HANDLE };
    for ([_]Named{ .{ "input", r.in }, .{ "none", null }, .{ "closed", closed }, .{ "reads", reads }, .{ "writes", writes } }) |h| {
        r.line("handle {s}", .{h[0]});
        var i: console.CONSOLE_SCREEN_BUFFER_INFO = undefined;
        var c: console.CONSOLE_CURSOR_INFO = undefined;
        var m: console.CONSOLE_MODE = undefined;
        var n: u32 = 0;
        r.check("  info", kernel32.GetConsoleScreenBufferInfo(h[1], &i));
        r.check("  cursor", kernel32.GetConsoleCursorInfo(h[1], &c));
        r.check("  move", kernel32.SetConsoleCursorPosition(h[1], .{ .X = 0, .Y = 0 }));
        r.check("  attribute", kernel32.SetConsoleTextAttribute(h[1], @bitCast(@as(u16, 7))));
        r.check("  write", kernel32.WriteConsoleW(h[1], @ptrCast(L("x")), 1, &n, null));
        r.check("  write file", kernel32.WriteFile(h[1], "x", 1, &n, null));
        if (h[1] != r.in) r.check("  mode", kernel32.GetConsoleMode(h[1], &m));
    }
    _ = kernel32.CloseHandle(reads);
    _ = kernel32.CloseHandle(writes);
}

fn open(name: [*:0]const u16, access: u32) ?HANDLE {
    return kernel32.CreateFileW(name, @bitCast(access), .{ .READ = 1, .WRITE = 1 }, null, fs.OPEN_EXISTING, .{}, null);
}
