//! Probes of text: what each output mode makes of it, by where the cursor
//! is after each write. The test compares the screen as well.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");

const kernel32 = win32.kernel32;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const processed = 1;
const wrap = 2;
const vt = 4;
const no_return = 8;

pub fn run(r: *Report) void {
    const modes = [_]u32{ processed | wrap, processed | wrap | vt, processed | wrap | no_return, processed | wrap | vt | no_return, wrap, processed, processed | vt };
    const samples = [_][]const u8{
        "ab\r\ncd\nef",
        "\tx\ty\t\tz",
        "abc\x08\x08X\x08",
        "\x1b[1mbold\x00\x01\x02\x7Fend",
        "0123456789012345678901234567890123456789",
        "0123456789012345678901234567890123456789\r\nnext",
        "0123456789012345678901234567890123456789012345",
        "\r\x08back",
        "\x07bell\x0B\x0C",
    };
    for (modes) |m| {
        for (samples, 0..) |s, i| {
            r.mode(processed | wrap | vt);
            r.write("\x1b[0m\x1b[2J\x1b[H");
            r.mode(m);
            r.write(s);
            r.line("mode {x} sample {d}", .{ m, i });
            r.cursor("  cursor");
            r.write("|");
            r.cursor("  after");
        }
    }
    r.mode(processed | wrap);
    r.write("\x1b");
    pages(r);
    scrolling(r);
}

fn pages(r: *Report) void {
    r.mode(processed | wrap | vt);
    r.write("\x1b[2J\x1b[H");
    var n: u32 = 0;
    r.write("caf\x82 ");
    _ = kernel32.SetConsoleOutputCP(1252);
    r.check("latin", kernel32.WriteConsoleA(r.out, "caf\xE9 ", 5, &n, null));
    r.line("  wrote {d}", .{n});
    _ = kernel32.SetConsoleOutputCP(932);
    // a character of two bytes in two writes
    r.write("\x82");
    r.cursor("half");
    r.write("\xA0");
    r.cursor("whole");
    _ = kernel32.SetConsoleOutputCP(65001);
    r.write("\xF0\x9F");
    r.cursor("half");
    r.write("\x98\x80 \u{E9}e\u{301}");
    r.cursor("whole");
    r.check("wide", kernel32.WriteConsoleW(r.out, @ptrCast(L(" \u{4E00}\u{1F468}\u{200D}\u{1F469} z")), 10, &n, null));
    r.line("  wrote {d}", .{n});
    r.cursor("  cursor");
    r.mode(processed | wrap);
    r.write("\r\n\u{4E00}\x08a\x01b\x1Bc");
    r.cursor("without sequences");
    _ = kernel32.SetConsoleOutputCP(437);
    r.write("\x01b\x1Bc");
    r.cursor("in 437");
}

/// Past the last row, in both kinds of text, in a color.
fn scrolling(r: *Report) void {
    r.mode(processed | wrap | vt);
    r.write("\x1b[10;1Hlast\r\n\x1b[44mblue\r\n");
    r.cursor("scrolled");
    r.mode(processed | wrap);
    r.write("more\r\nand more\r\n");
    r.cursor("scrolled");
    r.check("color", kernel32.SetConsoleTextAttribute(r.out, @bitCast(@as(u16, 0x4E))));
    r.write("yellow on red");
    r.check("color", kernel32.SetConsoleTextAttribute(r.out, @bitCast(@as(u16, 0x07))));
    r.write("plain\n");
}
