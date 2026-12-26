//! Probes of a console's input: what the terminal's bytes are as records and
//! as text, in each mode, and the calls on records. The test sends each
//! step's bytes once the screen says its number.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");

const console = win32.system.console;
const kernel32 = win32.kernel32;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const processed = 0x1;
const line = 0x2;
const window = 0x8;
const mouse = 0x10;
const extended = 0x80;
const vt = 0x200;

pub const Step = struct {
    mode: u32,
    read: enum { records, units, bytes, raw, ctrl, broken, held },
    /// The code page of the input.
    page: u32 = 65001,
    /// What the program writes first.
    say: []const u8 = "",
    /// The least records the terminal's answer to `say` makes; they are there
    /// before the screen says the step's number.
    answer: u32 = 0,
    /// The terminal's size before it sends.
    size: ?[2]u16 = null,
    /// Sent one after the other, with a pause between.
    send: []const []const u8,
    /// Sent again while the next step does not come: an event for a read that
    /// may not have begun when the first one arrives.
    again: bool = false,
};

/// Ends what is read.
const last = "z";

const keys = [_][]const u8{
    "aA1! ",                      "\u{E9}\u{20AC}",             "\u{1F600}",                                "\r\t\x7F\x08",               "\x00\x01\x0A\x1A\x1C\x1F",
    "\x1bx\x1bX\x1b1",            "\x1b[A\x1b[B\x1b[H\x1b[F",   "\x1b[1;5C\x1b[1;2D\x1b[1;3A",              "\x1bOP\x1bOA",               "\x1b[2~\x1b[3~\x1b[5~\x1b[6;5~",
    "\x1b[15~\x1b[24~\x1b[17;2~", "\x1b[Z",                     "\x1b[65;30;97;1;0;1_\x1b[65;30;97;0;0;1_", "\x1b[13;28;13;1;8;3_",       "\x1b[<0;3;4M\x1b[<0;3;4m",
    "\x1b[<64;5;5M\x1b[<65;5;5M", "\x1b[<35;6;6M\x1b[<35;7;6M", "\x1b[<2;1;1M\x1b[<34;2;1M\x1b[<2;2;1m",    "\x1b[<16;9;9M\x1b[<16;9;9m", "\x1b[200~p q\r\x1b[201~",
    "\x1b[1;1R",                  "\x1b[?5x",                   "\x1b\r",
};

fn keySteps(comptime mode: u32) [keys.len + 1]Step {
    var out: [keys.len + 1]Step = undefined;
    for (keys, out[0..keys.len]) |k, *o| o.* = .{ .mode = mode, .read = .records, .send = &.{ k, last } };
    out[keys.len] = .{ .mode = mode, .read = .records, .send = &.{ "\x1b", last } };
    return out;
}

pub const steps = keySteps(window | mouse | extended) ++ keySteps(vt | extended) ++ [_]Step{
    .{ .mode = extended, .read = .units, .send = &.{ "ab\u{E9}\u{1F600}\r\x01\x1b[A\x00", last } },
    .{ .mode = extended, .read = .bytes, .send = &.{ "ab\u{E9}\u{20AC}\r", last } },
    .{ .mode = extended, .read = .bytes, .page = 437, .send = &.{ "ab\u{E9}\u{4E00}", last } },
    .{ .mode = extended, .read = .bytes, .page = 932, .send = &.{ "a\u{4E00}\u{3042}", last } },
    .{ .mode = extended, .read = .raw, .page = 437, .send = &.{ "raw\u{E9}", last } },
    .{ .mode = extended | processed, .read = .raw, .send = &.{"\x1Aab"} },
    .{ .mode = extended | vt, .read = .bytes, .send = &.{ "\x1b[Ax\u{E9}\x03", last } },
    .{ .mode = extended, .read = .records, .say = "\x1b[3;5H\x1b[6n", .answer = 6, .send = &.{last} },
    .{ .mode = extended | vt, .read = .bytes, .say = "\x1b[4;2H\x1b[6n", .answer = 6, .send = &.{last} },
    .{ .mode = extended | vt, .read = .bytes, .say = "\x1b[?1h", .send = &.{ "\x1bOA", last } },
    .{ .mode = extended | processed, .read = .ctrl, .send = &.{"\x03"} },
    .{ .mode = extended, .read = .records, .send = &.{ "\x03", last } },
    .{ .mode = extended | processed, .read = .broken, .send = &.{"\x1b[3;70;3;1;8;1_"}, .again = true },
    .{ .mode = extended | processed | line, .read = .held, .send = &.{ "\x13", "", "", "", "q" } },
};

var events: [2]u32 = @splat(0);
var got_event: ?win32.foundation.HANDLE = null;

fn onCtrl(event: u32) callconv(.winapi) i32 {
    if (event < events.len) events[event] += 1;
    _ = kernel32.SetEvent(got_event);
    return 1;
}

pub fn run(r: *Report) void {
    got_event = kernel32.CreateEventW(null, 0, 0, null);
    _ = kernel32.SetConsoleCtrlHandler(null, 0);
    _ = kernel32.SetConsoleCtrlHandler(onCtrl, 1);
    r.mode(7);
    for (steps, 0..) |s, i| {
        r.line("step {d}, mode {x}", .{ i, s.mode });
        _ = kernel32.SetConsoleCP(s.page);
        r.check("  mode", kernel32.SetConsoleMode(r.in, @bitCast(s.mode)));
        if (s.answer != 0) {
            r.write(s.say);
            // the test fails, as it does for any code but 0
            if (!awaits(r, s.answer)) kernel32.ExitProcess(9);
        }
        var buf: [32]u8 = undefined;
        r.write(std.fmt.bufPrint(&buf, "\x1b[H\x1b[2Kstep {d};", .{i}) catch unreachable);
        if (s.answer == 0) r.write(s.say);
        switch (s.read) {
            .records => records(r),
            .units => units(r),
            .bytes => bytes(r, false),
            .raw => bytes(r, true),
            .ctrl => {
                _ = kernel32.WaitForSingleObject(got_event, 5000);
                r.line("  events {any}", .{events});
            },
            .broken => {
                var n: u32 = 7;
                var b: [8]u8 = undefined;
                r.check("  read", kernel32.ReadFile(r.in, &b, b.len, &n, null));
                r.line("  {d} bytes", .{n});
                _ = kernel32.WaitForSingleObject(got_event, 5000);
                r.line("  events {d}, {}", .{ events[0], events[1] != 0 });
            },
            .held => {
                kernel32.Sleep(120);
                const from = kernel32.GetTickCount64();
                r.write("held");
                r.line("  held: {}", .{kernel32.GetTickCount64() - from > 50});
            },
        }
        drain(r);
    }
    calls(r);
}

/// Waits until at least `n` records are there to read.
fn awaits(r: *Report, n: u32) bool {
    for (0..500) |_| {
        var have: u32 = 0;
        _ = kernel32.GetNumberOfConsoleInputEvents(r.in, &have);
        if (have >= n) return true;
        kernel32.Sleep(10);
    }
    return false;
}

/// What comes after the last character read, as its key is let go.
fn drain(r: *Report) void {
    kernel32.Sleep(40);
    _ = kernel32.FlushConsoleInputBuffer(r.in);
}

fn show(r: *Report, i: console.INPUT_RECORD) void {
    switch (i.EventType) {
        1 => {
            const k = i.Event.KeyEvent;
            r.line("  key {s} x{d} vk {x} scan {x} unit {x} state {x}", .{ if (k.bKeyDown != 0) "down" else "up", k.wRepeatCount, k.wVirtualKeyCode, k.wVirtualScanCode, k.uChar.UnicodeChar, k.dwControlKeyState });
        },
        2 => {
            const m = i.Event.MouseEvent;
            r.line("  mouse {d},{d} buttons {x} state {x} flags {x}", .{ m.dwMousePosition.X, m.dwMousePosition.Y, m.dwButtonState, m.dwControlKeyState, m.dwEventFlags });
        },
        4 => r.line("  size {d},{d}", .{ i.Event.WindowBufferSizeEvent.dwSize.X, i.Event.WindowBufferSizeEvent.dwSize.Y }),
        0x10 => r.line("  focus {d}", .{i.Event.FocusEvent.bSetFocus}),
        else => r.line("  type {x}", .{i.EventType}),
    }
}

fn records(r: *Report) void {
    while (true) {
        if (kernel32.WaitForSingleObject(r.in, 5000) != win32.foundation.WAIT_OBJECT_0) return r.line("  no more", .{});
        var some: [3]console.INPUT_RECORD = undefined;
        var n: u32 = 0;
        if (kernel32.ReadConsoleInputW(r.in, &some, some.len, &n) == 0) return r.line("  no read", .{});
        for (some[0..n]) |i| {
            if (i.EventType == 1 and i.Event.KeyEvent.uChar.UnicodeChar == last[0]) return;
            show(r, i);
        }
    }
}

fn units(r: *Report) void {
    while (true) {
        var some: [4]u16 = undefined;
        var n: u32 = 0;
        if (kernel32.ReadConsoleW(r.in, &some, some.len, &n, null) == 0) return r.line("  no read", .{});
        for (some[0..n]) |u| {
            if (u == last[0]) return;
            r.line("  unit {x}", .{u});
        }
    }
}

fn bytes(r: *Report, file: bool) void {
    while (true) {
        var some: [2]u8 = undefined;
        var n: u32 = 0;
        const ok = if (file) kernel32.ReadFile(r.in, &some, some.len, &n, null) else kernel32.ReadConsoleA(r.in, &some, some.len, &n, null);
        if (ok == 0) return r.line("  no read", .{});
        if (n == 0) return r.line("  the end", .{});
        for (some[0..n]) |b| {
            if (b == last[0]) return;
            r.line("  byte {x}", .{b});
        }
    }
}

fn typed(down: bool, unit: u16) console.INPUT_RECORD {
    var i = std.mem.zeroes(console.INPUT_RECORD);
    i.EventType = 1;
    i.Event = .{ .KeyEvent = .{ .bKeyDown = @intFromBool(down), .wRepeatCount = 1, .wVirtualKeyCode = 'K', .wVirtualScanCode = 5, .uChar = .{ .UnicodeChar = unit }, .dwControlKeyState = 0 } };
    return i;
}

fn waiting(r: *Report, name: []const u8) void {
    var n: u32 = 99;
    r.check(name, kernel32.GetNumberOfConsoleInputEvents(r.in, &n));
    r.line("  {d} wait", .{n});
}

/// All that is there, without waiting.
fn rest(r: *Report, wide: bool) void {
    while (true) {
        var n: u32 = 0;
        _ = kernel32.GetNumberOfConsoleInputEvents(r.in, &n);
        if (n == 0) return;
        var one: [1]console.INPUT_RECORD = undefined;
        if ((if (wide) kernel32.ReadConsoleInputW(r.in, &one, 1, &n) else kernel32.ReadConsoleInputA(r.in, &one, 1, &n)) == 0) return r.line("  no read", .{});
        for (one[0..n]) |i| show(r, i);
    }
}

fn calls(r: *Report) void {
    for ([_]u32{ 0, 1, 7, 0x17, 4, 0x1F, 0x3F, 0x7F, 0xFF, 0x80, 0x1FF, 0x3FF, 0x400, 0x207, 0xA7, 0x17 }) |m| {
        var now: console.CONSOLE_MODE = undefined;
        r.line("set {x}", .{m});
        r.check("  set", kernel32.SetConsoleMode(r.in, @bitCast(m)));
        r.check("  get", kernel32.GetConsoleMode(r.in, &now));
        r.line("  now {x}", .{@as(u32, @bitCast(now))});
    }
    _ = kernel32.SetConsoleMode(r.in, @bitCast(@as(u32, extended)));
    waiting(r, "none");
    var n: u32 = 0;
    const some = [_]console.INPUT_RECORD{ typed(true, 'k'), typed(false, 'k'), typed(true, 0xE9) };
    r.check("write", kernel32.WriteConsoleInputW(r.in, &some, some.len, &n));
    r.line("  {d} written", .{n});
    // the same key again joins the last, written alone
    r.check("again", kernel32.WriteConsoleInputW(r.in, some[2..], 1, &n));
    r.line("  {d} written", .{n});
    waiting(r, "count");
    var seen: [8]console.INPUT_RECORD = undefined;
    r.check("peek", kernel32.PeekConsoleInputW(r.in, &seen, 2, &n));
    for (seen[0..n]) |i| show(r, i);
    waiting(r, "count");
    rest(r, true);
    for ([_]u32{ 437, 932, 65001 }) |page| {
        r.line("page {d}", .{page});
        _ = kernel32.SetConsoleCP(page);
        const wide = [_]console.INPUT_RECORD{ typed(true, 'k'), typed(true, 0xE9), typed(false, 0xE9), typed(true, 0x3042) };
        r.check("write", kernel32.WriteConsoleInputW(r.in, &wide, wide.len, &n));
        r.check("peek", kernel32.PeekConsoleInputA(r.in, &seen, seen.len, &n));
        for (seen[0..n]) |i| show(r, i);
        rest(r, false);
        // bytes as Windows' own code pages have them, a pair in two calls
        const narrow = [_]console.INPUT_RECORD{ typed(true, 'k'), typed(true, 0x82), typed(true, 0xA0) };
        r.check("write bytes", kernel32.WriteConsoleInputA(r.in, narrow[0..2], 2, &n));
        r.line("  {d} written", .{n});
        r.check("write bytes", kernel32.WriteConsoleInputA(r.in, narrow[2..], 1, &n));
        r.line("  {d} written", .{n});
        rest(r, true);
    }
    var gained = std.mem.zeroes(console.INPUT_RECORD);
    gained.EventType = 0x10;
    gained.Event = .{ .FocusEvent = .{ .bSetFocus = 1 } };
    r.check("focus", kernel32.WriteConsoleInputW(r.in, &.{gained}, 1, &n));
    rest(r, true);
    r.check("write", kernel32.WriteConsoleInputW(r.in, &some, some.len, &n));
    r.check("flush", kernel32.FlushConsoleInputBuffer(r.in));
    waiting(r, "flushed");
    r.check("write", kernel32.WriteConsoleInputW(r.in, &some, some.len, &n));
    r.check("flush file", kernel32.FlushFileBuffers(r.in));
    waiting(r, "flushed");
    r.check("flush output", kernel32.FlushFileBuffers(r.out));
    // the wrong handle for each
    r.check("read of output", kernel32.ReadConsoleInputW(r.out, &seen, 1, &n));
    r.check("write to output", kernel32.WriteConsoleInputW(r.out, &some, 1, &n));
    r.check("count of output", kernel32.GetNumberOfConsoleInputEvents(r.out, &n));
    r.check("flush of output", kernel32.FlushConsoleInputBuffer(r.out));
    var unit: [1]u16 = undefined;
    r.check("text of output", kernel32.ReadConsoleW(r.out, &unit, 1, &n, null));
    r.check("write of input", kernel32.WriteConsoleW(r.in, @ptrCast(L("x")), 1, &n, null));
    r.check("text of no room", kernel32.ReadConsoleW(r.in, &unit, 0, &n, null));
}
