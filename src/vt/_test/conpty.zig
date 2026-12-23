//! Widths: Windows' pseudo console and the screen place the cursor alike
//! after characters both take to be as wide. A PowerShell writes each
//! sample between brackets and notes where the console's cursor is after
//! it, then goes back to each line by its row and column (which the console
//! sends as an absolute position) and writes over the closing bracket.
//! Where the two disagree on a width (combining marks, emoji sequences,
//! which the console counts code point by code point), the mark lands
//! elsewhere: those are left out (chasingdaylight/riptide#522).
const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const Screen = @import("../Screen.zig");
const util = @import("util.zig");
const pc = @import("../../_os/windows/pseudoconsole.zig");
const Job = @import("../../_os/windows/job.zig").Job;

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;
const kernel32 = win32.kernel32;

/// Samples the two agree on: wide, emoji, ambiguous (one cell in both).
const samples = [_][]const u21{
    &.{ 0x4E2D, 0x6587 }, // CJK
    &.{0xD55C}, // a Hangul syllable
    &.{0xFF21}, // fullwidth A
    &.{0x1F600}, // an emoji
    &.{ 0x2764, 0xFE0F }, // heart and VS16
    &.{0x00B7}, // ambiguous: middle dot
    &.{0x2500}, // ambiguous: box drawing
    &.{0x03B1}, // ambiguous: alpha
    &.{0x2460}, // ambiguous: circled 1
};

const Reader = struct {
    out: std.ArrayList(u8) = .empty,

    fn run(self: *Reader, h: win32.foundation.HANDLE) void {
        var buf: [4096]u8 = undefined;
        while (true) {
            var n: u32 = 0;
            if (kernel32.ReadFile(h, &buf, buf.len, &n, null) == 0 or n == 0) return;
            self.out.appendSlice(gpa, buf[0..n]) catch return;
        }
    }
};

fn letter(i: usize) u8 {
    return @as(u8, 'A') + @as(u8, @intCast(i));
}

fn commandLine(out: *std.ArrayList(u8)) !void {
    try out.appendSlice(gpa, "powershell.exe -NoLogo -NoProfile -NonInteractive -Command \"" ++
        "[Console]::OutputEncoding=[Text.Encoding]::UTF8;$p=@();" ++
        "function S($n,[int[]]$c){$s=-join($c|ForEach-Object{[char]::ConvertFromUtf32($_)});" ++
        "[Console]::Write($n+'['+$s+']');$script:p+=,@([Console]::CursorLeft,[Console]::CursorTop);[Console]::WriteLine()};");
    for (samples, 0..) |chars, i| {
        try out.print(gpa, "S {c} ", .{letter(i)});
        for (chars, 0..) |ch, j| try out.print(gpa, "{s}0x{X}", .{ if (j == 0) "" else ",", ch });
        try out.append(gpa, ';');
    }
    // a frame of its own, so the console moves to each line by its position
    try out.appendSlice(gpa, "Start-Sleep -Milliseconds 300;" ++
        "foreach($q in $p){[Console]::SetCursorPosition($q[0]-1,$q[1]);[Console]::Write('<')};" ++
        "[Console]::SetCursorPosition(0,$p.Count)\"");
}

test "vt conpty: the cursor is where the pseudo console puts it, after wide and ambiguous characters" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var cmd: std.ArrayList(u8) = .empty;
    defer cmd.deinit(gpa);
    try commandLine(&cmd);
    const job = try Job.create();
    defer job.close();
    const console = try pc.PseudoConsole.create(.{ .columns = 40, .rows = 20 });
    var reader: Reader = .{};
    defer reader.out.deinit(gpa);
    const thread = try std.Thread.spawn(.{}, Reader.run, .{ &reader, console.output });
    var closed = false;
    defer if (!closed) {
        console.close();
        thread.join();
    };
    const p = try console.spawn(gpa, cmd.items, null, job, null);
    defer p.close();
    for (0..3000) |_| {
        if (p.exitCode() != null) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    } else p.kill();
    // what the console still draws of the last output
    try io.sleep(.fromMilliseconds(200), .awake);
    console.close();
    thread.join();
    closed = true;
    try testing.expectEqual(@as(?u32, 0), p.exitCode());

    var s = try Screen.init(gpa, 40, 20, 100);
    defer s.deinit();
    s.feed(reader.out.items);
    var want: std.ArrayList(u8) = .empty;
    defer want.deinit(gpa);
    for (samples, 0..) |chars, i| {
        try want.print(gpa, "{c}[", .{letter(i)});
        for (chars) |ch| {
            var b: [4]u8 = undefined;
            try want.appendSlice(gpa, b[0..try std.unicode.utf8Encode(ch, &b)]);
        }
        try want.appendSlice(gpa, "<|");
    }
    const got = try util.text(&s);
    defer gpa.free(got);
    try testing.expectStringStartsWith(got, want.items);
}
