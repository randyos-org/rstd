//! Probes of the console's size, asked for and given, and of the calls about
//! a window. The packaged host takes another size from a program; what is
//! after one is compared in `sizes` alone.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");
const Step = @import("input.zig").Step;

const console = win32.system.console;
const kernel32 = win32.kernel32;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

/// The terminal's, each with what is typed after it.
const given = [_]struct { [2]u16, []const u8 }{
    .{ .{ 50, 12 }, "z" }, .{ .{ 30, 12 }, "z" }, .{ .{ 40, 8 }, "z" },      .{ .{ 40, 8 }, "z" },
    .{ .{ 24, 9 }, "z" },  .{ .{ 40, 10 }, "z" }, .{ .{ 30, 10 }, " on\r" }, .{ .{ 40, 10 }, " on\r" },
    .{ .{ 40, 6 }, "z" },  .{ .{ 40, 10 }, "z" },
};

pub const steps = blk: {
    var out: [given.len]Step = undefined;
    for (given, &out) |g, *o| o.* = .{ .mode = 0, .read = .records, .size = g[0], .send = &.{g[1]} };
    const all = out;
    break :blk all;
};

pub fn run(r: *Report) void {
    r.mode(7);
    window(r);
    for (0..steps.len) |i| {
        if (i == 6 or i == 7) lines(r, i) else events(r, i);
    }
}

fn info(r: *Report, name: []const u8) void {
    var i: console.CONSOLE_SCREEN_BUFFER_INFO = undefined;
    if (!r.result(name, kernel32.GetConsoleScreenBufferInfo(r.out, &i))) return;
    r.line("  size {d}x{d} window {d},{d} to {d},{d} cursor {d},{d}", .{ i.dwSize.X, i.dwSize.Y, i.srWindow.Left, i.srWindow.Top, i.srWindow.Right, i.srWindow.Bottom, i.dwCursorPosition.X, i.dwCursorPosition.Y });
}

/// Records until the last key, with the event for a new size among them
/// only where asked for.
fn events(r: *Report, i: usize) void {
    const wanted = i != 3;
    _ = kernel32.SetConsoleMode(r.in, @bitCast(@as(u32, if (wanted) 0x98 else 0x90)));
    var buf: [400]u8 = undefined;
    r.write(std.fmt.bufPrint(&buf, "\x1b[2J\x1b[Hstep {d};\r\nthirty-four characters in this line|\r\nshort\r\n\x1b[31mred\x1b[m and more of it for the end\r\nlast", .{i}) catch unreachable);
    r.line("given {d}", .{i});
    var size: ?console.COORD = null;
    while (true) {
        var record: console.INPUT_RECORD = undefined;
        var n: u32 = 0;
        if (kernel32.ReadConsoleInputW(r.in, @ptrCast(&record), 1, &n) == 0) return r.line("  no read", .{});
        if (record.EventType == 4) size = record.Event.WindowBufferSizeEvent.dwSize;
        if (record.EventType == 1 and record.Event.KeyEvent.bKeyDown != 0 and record.Event.KeyEvent.uChar.UnicodeChar == 'z') break;
    }
    // there may be one before for the height or the width alone
    if (size) |s| r.line("  now {d}x{d}", .{ s.X, s.Y });
    info(r, "  after");
    for (0..12) |y| {
        var units: [60]u16 = undefined;
        var n: u32 = 0;
        if (kernel32.ReadConsoleOutputCharacterW(r.out, @ptrCast(&units), 50, .{ .X = 0, .Y = @intCast(y) }, &n) == 0) break;
        r.text("  row", units[0..n]);
    }
    _ = kernel32.FlushConsoleInputBuffer(r.in);
}

/// A line being typed, with as much there already that it takes more rows
/// or fewer.
fn lines(r: *Report, i: usize) void {
    _ = kernel32.SetConsoleMode(r.in, @bitCast(@as(u32, 0x87)));
    var buf: [100]u8 = undefined;
    r.write(std.fmt.bufPrint(&buf, "\x1b[2J\x1b[Hstep {d};\r\n> ", .{i}) catch unreachable);
    const first = L("what was there and is of more than thirty");
    r.write("what was there and is of more than thirty");
    r.line("typed {d}", .{i});
    var some: [128]u16 = undefined;
    @memcpy(some[0..first.len], first);
    var control: console.CONSOLE_READCONSOLE_CONTROL = .{ .nLength = @sizeOf(console.CONSOLE_READCONSOLE_CONTROL), .nInitialChars = first.len, .dwCtrlWakeupMask = 0, .dwControlKeyState = 0 };
    var n: u32 = 0;
    r.check("  read", kernel32.ReadConsoleW(r.in, &some, some.len, &n, &control));
    r.text("  text", some[0..n]);
    info(r, "  after");
}

fn window(r: *Report) void {
    font(r, "font at first");
    var f = std.mem.zeroes(console.CONSOLE_FONT_INFOEX);
    f.cbSize = @sizeOf(@TypeOf(f));
    f.dwFontSize = .{ .X = 0, .Y = 20 };
    f.FontWeight = 700;
    f.FontFamily = 0x36;
    @memcpy(f.FaceName[0..11], L("Courier New"));
    r.check("set the font", kernel32.SetCurrentConsoleFontEx(r.out, 0, &f));
    font(r, "font then");
    var mode: u32 = 77;
    r.check("display mode", kernel32.GetConsoleDisplayMode(&mode));
    r.line("  = {x}", .{mode});
    for ([_]u32{ 0, 1, 2, 4 }) |m| {
        var size: console.COORD = .{ .X = 77, .Y = 77 };
        r.line("display mode {d}", .{m});
        r.check("  set", kernel32.SetConsoleDisplayMode(r.out, m, &size));
        r.line("  {d}x{d}", .{ size.X, size.Y });
    }
    var selection: console.CONSOLE_SELECTION_INFO = undefined;
    r.check("selection", kernel32.GetConsoleSelectionInfo(&selection));
    r.line("  {any}", .{selection});
    var buttons: u32 = 77;
    r.check("buttons", kernel32.GetNumberOfConsoleMouseButtons(&buttons));
    r.line("  = {d}", .{buttons});
    handle(r);
}

fn handle(r: *Report) void {
    const user32 = win32.user32;
    const h = kernel32.GetConsoleWindow();
    r.line("window: {}, {}", .{ h != null, h == kernel32.GetConsoleWindow() });
    if (h == null) return;
    var name: [64]u16 = undefined;
    r.text("  class", name[0..@intCast(user32.GetClassNameW(h, @ptrCast(&name), name.len))]);
    r.line("  shown {d}", .{user32.IsWindowVisible(h)});
    // a message to it comes back
    r.line("  title {d}", .{user32.SendMessageW(h, 14, 0, 0)});
}

/// Zig 0.17.1 takes a 32-bit function to return such a structure through memory.
const fontSize: *const fn (?win32.foundation.HANDLE, u32) callconv(.winapi) u32 = @ptrCast(&kernel32.GetConsoleFontSize);

fn font(r: *Report, name: []const u8) void {
    for ([_]i32{ 0, 1 }) |maximum| {
        var f = std.mem.zeroes(console.CONSOLE_FONT_INFOEX);
        f.cbSize = @sizeOf(@TypeOf(f));
        r.line("{s}, {d}", .{ name, maximum });
        r.check("  get", kernel32.GetCurrentConsoleFontEx(r.out, maximum, &f));
        r.line("  {d}: {d}x{d}, family {x}, weight {d}", .{ f.nFont, f.dwFontSize.X, f.dwFontSize.Y, f.FontFamily, f.FontWeight });
        r.text("  face", std.mem.sliceTo(&f.FaceName, 0));
    }
    for ([_]u32{ 0, 1 }) |i| {
        const size: packed struct(u32) { X: i16, Y: i16 } = @bitCast(fontSize(r.out, i));
        r.line("  size of {d}: {d}x{d}", .{ i, size.X, size.Y });
    }
}
