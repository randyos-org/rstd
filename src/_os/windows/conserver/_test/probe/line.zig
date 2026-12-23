//! Probes of reads in line mode: what the editor makes of keys, and how the
//! line comes to the program in reads too small for it. The test compares
//! the screen as well.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");
const Step = @import("input.zig").Step;

const console = win32.system.console;
const kernel32 = win32.kernel32;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const edited = 0x87;

const Read = struct {
    mode: u32 = edited,
    /// Units, or bytes where `narrow`.
    room: u32 = 64,
    narrow: enum { no, console, file } = .no,
    page: u32 = 65001,
    say: []const u8 = "> ",
    /// Of `say`'s end, what is edited on.
    initial: [:0]const u16 = &.{},
    wakeup: u32 = 0,
    keys: []const u8,
};

const reads = [_]Read{
    .{ .keys = "hello\r" },
    .{ .keys = "held\x1b[D\x1b[Dxy\r" },
    .{ .keys = "one two/three  four\x1b[1;5D\x1b[1;5DX\x1b[1;5DY\x1b[1;5CZ\r" },
    .{ .keys = "abcdef\x1b[H\x1b[3~\x1b[C\x1b[1;5F\r" },
    .{ .keys = "abcdef\x1b[D\x1b[D\x1b[1;5H-\r" },
    .{ .keys = "abc\x7F\x7Fd e\x08f\r" },
    .{ .keys = "gone\x1b[27;1;27;1;0;1_new\r" },
    .{ .keys = "abc\x1b[H\x1b[2~XY\x1b[2~Z\r" },
    .{ .keys = "a\tb\x01c\r" },
    .{ .keys = "\u{4E00}\u{1F600}e\u{301}\x7F\x7F\x7Fx\r" },
    .{ .keys = "\u{4E00}\u{1F600}\x1b[D\x1b[D\x1b[3~\r" },
    .{ .keys = "0123456789012345678901234567890123456789\r" },
    .{ .keys = "01234567890123456789012345678901234567\r" },
    .{ .keys = "0123456789012345678901234567890123456789abcdef\x7F\x7F\x7F\x7F\x7F\x7F\x7F\x7F\x7F!\r" },
    .{ .keys = "0123456789012345678901234567890123456\u{4E00}x\r" },
    .{ .keys = "\x1Azz\r" },
    .{ .keys = "\x1b[17~\r" },
    .{ .keys = "a longer line than there is room for\r", .room = 5 },
    .{ .keys = "bytes \u{E9}\u{20AC}\u{1F600}\r", .room = 3, .narrow = .console },
    .{ .keys = "bytes \u{E9}\u{E0}\r", .room = 4, .narrow = .file, .page = 437 },
    .{ .keys = "\x1Afile\r", .narrow = .file },
    .{ .keys = "not shown\r", .mode = 0x83 },
    .{ .keys = "raw\x7F\r", .mode = 0x86 },
    .{ .keys = "over\x1b[H\x1b[Cxx\r", .mode = 0x87 },
    .{ .keys = "insert\x1b[Hxx\r", .mode = 0xA7 },
    .{ .keys = "ab\tcd\r", .wakeup = 1 << 9 },
    .{ .keys = "abcd\x1b[D\x1b[D\t", .wakeup = 1 << 9 },
    .{ .keys = "\x7F\x7Fx\r", .say = "> dir", .initial = L("dir"), .wakeup = 1 << 9 },
    .{ .keys = "\x1b[H.\r", .say = "> 0123456789012345678901234567890123456789", .initial = L("0123456789012345678901234567890123456789") },
    .{ .keys = "at the end\r", .say = "\x1b[10;30H> " },
    .{ .keys = "two lines\rsecond\r", .room = 4 },
    .{ .keys = "colors\r", .say = "\x1b[31m> \x1b[44m" },
};

pub const steps = blk: {
    var out: [reads.len]Step = undefined;
    for (reads, &out) |r, *o| o.* = .{ .mode = r.mode, .read = .units, .send = &.{r.keys} };
    const all = out;
    break :blk all;
};

pub fn run(r: *Report) void {
    r.mode(7);
    for (reads, 0..) |s, i| {
        r.line("step {d}, mode {x}", .{ i, s.mode });
        _ = kernel32.SetConsoleCP(s.page);
        _ = kernel32.SetConsoleMode(r.in, @bitCast(s.mode));
        var buf: [32]u8 = undefined;
        // the rest of the screen stays for the comparison of the last
        r.write(std.fmt.bufPrint(&buf, "\x1b[m\x1b[J\x1b[H\x1b[2Kstep {d};\r\n\x1b[J", .{i}) catch unreachable);
        r.write(s.say);
        r.cursor("  from");
        lines(r, s);
        r.cursor("  to");
        _ = kernel32.FlushConsoleInputBuffer(r.in);
    }
}

/// Reads until the end of a line, and until nothing waits.
fn lines(r: *Report, s: Read) void {
    var more: usize = std.mem.count(u8, s.keys, "\r");
    while (true) {
        var n: u32 = 0;
        if (s.narrow != .no) {
            var some: [64]u8 = undefined;
            const ok = if (s.narrow == .file) kernel32.ReadFile(r.in, &some, s.room, &n, null) else kernel32.ReadConsoleA(r.in, &some, s.room, &n, null);
            if (ok == 0) return r.check("  read", ok);
            r.line("  bytes {x}", .{some[0..n]});
            if (n == 0) return;
            if (some[n - 1] == '\n') more -= 1;
        } else {
            var some: [64]u16 = undefined;
            @memcpy(some[0..s.initial.len], s.initial);
            var control: console.CONSOLE_READCONSOLE_CONTROL = .{ .nLength = @sizeOf(console.CONSOLE_READCONSOLE_CONTROL), .nInitialChars = @intCast(s.initial.len), .dwCtrlWakeupMask = s.wakeup, .dwControlKeyState = 0x55 };
            const ok = kernel32.ReadConsoleW(r.in, &some, s.room, &n, &control);
            if (ok == 0) return r.check("  read", ok);
            r.text("  text", some[0..n]);
            if (s.wakeup != 0) r.line("  held {x}", .{control.dwControlKeyState});
            if (n == 0) return;
            if (some[n - 1] == '\t') return;
            if (some[n - 1] == '\n' or (s.mode & 1 == 0 and some[n - 1] == '\r')) more -= 1;
        }
        if (more == 0) return;
    }
}
