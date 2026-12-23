//! Probes of command history and `doskey`'s macros: the keys that bring a
//! line back, what a macro's line reads as, and the calls on both.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");
const Step = @import("input.zig").Step;

const console = win32.system.console;
const kernel32 = win32.kernel32;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const up = "\x1b[A";
const down = "\x1b[B";
const first = "\x1b[5~";
const last = "\x1b[6~";
const right = "\x1b[C";
const f3 = "\x1b[13~";
const f5 = "\x1b[15~";
const alt_f7 = "\x1b[18;3~";
const f8 = "\x1b[19~";
const alt_f10 = "\x1b[21;3~";

const typed = [_][]const u8{
    up ++ "a\r",        "first line\r",                  "second one\r",                "second one\r",                                     up ++ "\r",
    up ++ up ++ "\r",   up ++ up ++ down ++ "\r",        down ++ "\r",                  "third\r",                                          up ++ up ++ up ++ "\r",
    down ++ "\r",       first ++ "\r",                   last ++ "\r",                  first ++ last ++ "!\r",                             f5 ++ f5 ++ "\r",
    "se" ++ f8 ++ "\r", "fi" ++ f8 ++ f8 ++ "\r",        "zz" ++ f8 ++ "\r",            f8 ++ f8 ++ "\r",                                   f3 ++ "\r",
    "xy" ++ f3 ++ "\r", right ++ right ++ right ++ "\r", "x" ++ right ++ right ++ "\r", "longer than the last line" ++ right ++ f3 ++ "\r", up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ up ++ "\r",
};
const macros = [_][]const u8{ "hi\r", "HI there  you all\r", " hi\r", "two a b\r", "hi\x1b[H\r", "other\r" };
const after = [_][]const u8{ up ++ "\r", up ++ up ++ "\r", alt_f7 ++ up ++ "x\r", up ++ "\r", alt_f10 ++ "hi\r" };

pub const steps = blk: {
    const all = typed ++ macros ++ after;
    var out: [all.len]Step = undefined;
    for (all, &out) |k, *o| o.* = .{ .mode = 0x87, .read = .units, .send = &.{k} };
    const done = out;
    break :blk done;
};

/// This program's name, by which the console knows it.
var exe_buf: [512:0]u16 = undefined;
var exe: [:0]u16 = undefined;

pub fn run(r: *Report) void {
    const n = kernel32.GetModuleFileNameW(null, @ptrCast(&exe_buf), exe_buf.len);
    const from = std.mem.findScalarLast(u16, exe_buf[0..n], '\\').? + 1;
    exe = exe_buf[from..n :0];
    r.mode(7);
    info(r, "at first");
    for (0..typed.len) |i| line(r, i);
    list(r, "then");
    alias(r, "hi", L("hi"), L("hello $1, $*!"));
    alias(r, "two", L("Two"), L("one $1$Ttwo $2 $L$g$B$$"));
    alias(r, "none", L(""), L("x"));
    alias(r, "gone", L("gone"), L("x"));
    alias(r, "gone again", L("GONE"), null);
    alias(r, "gone more", L("gone"), null);
    for (typed.len..typed.len + macros.len) |i| line(r, i);
    aliases(r);
    for (typed.len + macros.len..steps.len) |i| line(r, i);
    list(r, "at the end");
    settings(r);
    aliases(r);
}

fn line(r: *Report, i: usize) void {
    r.line("step {d}", .{i});
    _ = kernel32.SetConsoleCP(65001);
    _ = kernel32.SetConsoleMode(r.in, @bitCast(@as(u32, 0x87)));
    var buf: [40]u8 = undefined;
    r.write(std.fmt.bufPrint(&buf, "\x1b[H\x1b[2Jstep {d};\r\n> ", .{i}) catch unreachable);
    while (true) {
        var some: [128]u16 = undefined;
        var n: u32 = 0;
        if (kernel32.ReadConsoleW(r.in, &some, some.len, &n, null) == 0) return r.line("  no read", .{});
        r.text("  text", some[0..n]);
        // the first line of the macro of two
        if (!std.mem.startsWith(u16, &some, L("one "))) break;
    }
    var shown: [80]u16 = undefined;
    var n: u32 = 0;
    _ = kernel32.ReadConsoleOutputCharacterW(r.out, @ptrCast(&shown), 80, .{ .X = 0, .Y = 1 }, &n);
    r.text("  shown", shown[0..n]);
    r.cursor("  cursor");
}

fn alias(r: *Report, name: []const u8, source: [:0]const u16, target: ?[:0]const u16) void {
    r.line("alias {s}", .{name});
    r.check("  add", kernel32.AddConsoleAliasW(@constCast(source.ptr), if (target) |t| @constCast(t.ptr) else null, exe.ptr));
}

/// Both spellings of each call, with room for all, for too little and none.
fn aliases(r: *Report) void {
    r.line("aliases: {d} {d}, programs: {d} {d}", .{ kernel32.GetConsoleAliasesLengthW(exe.ptr), kernel32.GetConsoleAliasesLengthA(@ptrCast(narrow(exe))), kernel32.GetConsoleAliasExesLengthW(), kernel32.GetConsoleAliasExesLengthA() });
    for ([_]u32{ 200, 10, 0 }) |room| {
        var units: [200]u16 = @splat('#');
        var bytes: [200]u8 = @splat('#');
        r.line("aliases in {d}", .{room});
        // no order is promised
        const n = got(r, "  units", kernel32.GetConsoleAliasesW(@ptrCast(&units), room, exe.ptr));
        if (n == 0) r.text("  text", units[0..4]) else sorted(r, units[0 .. n / 2]);
        const m = got(r, "  bytes", kernel32.GetConsoleAliasesA(@ptrCast(&bytes), room, @ptrCast(narrow(exe))));
        if (m == 0) r.line("  {x}", .{bytes[0..4]});
        _ = got(r, "  programs", kernel32.GetConsoleAliasExesW(@ptrCast(&units), room));
        r.text("  text", units[0..4]);
    }
    for ([_]struct { [:0]const u16, u32 }{ .{ L("hi"), 200 }, .{ L("HI"), 6 }, .{ L("hi"), 0 }, .{ L("no"), 200 }, .{ L(""), 200 } }) |a| {
        var units: [200]u16 = @splat('#');
        var bytes: [200]u8 = @splat('#');
        r.text("alias", a[0]);
        r.line("  room {d}", .{a[1]});
        _ = got(r, "  units", kernel32.GetConsoleAliasW(@constCast(a[0].ptr), @ptrCast(&units), a[1], exe.ptr));
        r.text("  text", units[0..16]);
        _ = got(r, "  bytes", kernel32.GetConsoleAliasA(@ptrCast(narrow(a[0])), @ptrCast(&bytes), a[1], @ptrCast(narrow(exe))));
        r.line("  {x}", .{bytes[0..16]});
    }
}

fn got(r: *Report, name: []const u8, n: u32) u32 {
    const err = kernel32.GetLastError();
    if (n == 0) r.line("{s}: error {d}", .{ name, @backingInt(err) }) else r.line("{s}: {d}", .{ name, n });
    return n;
}

fn sorted(r: *Report, all: []const u16) void {
    var parts: [8][]const u16 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u16, all[0..all.len -| 1], 0);
    while (it.next()) |p| : (n += 1) parts[n] = p;
    std.mem.sort([]const u16, parts[0..n], {}, struct {
        fn less(_: void, a: []const u16, b: []const u16) bool {
            return std.mem.order(u16, a, b) == .lt;
        }
    }.less);
    for (parts[0..n]) |p| r.text("  text", p);
}

var narrow_buf: [512]u8 = undefined;

/// ASCII alone.
fn narrow(text: [:0]const u16) [*:0]u8 {
    for (text, narrow_buf[0..text.len]) |u, *b| b.* = @intCast(u);
    narrow_buf[text.len] = 0;
    return @ptrCast(&narrow_buf);
}

fn info(r: *Report, name: []const u8) void {
    var h: console.CONSOLE_HISTORY_INFO = .{ .cbSize = @sizeOf(console.CONSOLE_HISTORY_INFO), .HistoryBufferSize = 0, .NumberOfHistoryBuffers = 0, .dwFlags = 0 };
    r.line("{s}", .{name});
    r.check("  info", kernel32.GetConsoleHistoryInfo(&h));
    // the flags of the packaged host are whatever was there
    r.line("  {d} of {d}", .{ h.NumberOfHistoryBuffers, h.HistoryBufferSize });
}

// what `doskey` uses of kernel32, which Windows' metadata does not have
extern "kernel32" fn GetConsoleCommandHistoryW(buffer: ?[*]u16, length: u32, exe: [*:0]const u16) callconv(.winapi) u32;
extern "kernel32" fn GetConsoleCommandHistoryLengthW(exe: [*:0]const u16) callconv(.winapi) u32;
extern "kernel32" fn GetConsoleCommandHistoryA(buffer: ?[*]u8, length: u32, exe: [*:0]const u8) callconv(.winapi) u32;
extern "kernel32" fn GetConsoleCommandHistoryLengthA(exe: [*:0]const u8) callconv(.winapi) u32;
extern "kernel32" fn ExpungeConsoleCommandHistoryW(exe: [*:0]const u16) callconv(.winapi) i32;
extern "kernel32" fn SetConsoleNumberOfCommandsW(number: u32, exe: [*:0]const u16) callconv(.winapi) i32;

fn list(r: *Report, name: []const u8) void {
    r.line("history {s}: {d} {d}", .{ name, GetConsoleCommandHistoryLengthW(exe.ptr), GetConsoleCommandHistoryLengthA(narrow(exe)) });
    for ([_]u32{ 2000, 10, 0 }) |room| {
        var units: [1000]u16 = @splat('#');
        var bytes: [2000]u8 = @splat('#');
        r.line("history in {d}", .{room});
        const n = got(r, "  units", GetConsoleCommandHistoryW(&units, room, exe.ptr));
        r.text("  text", units[0..@max(n / 2, 4)]);
        const m = got(r, "  bytes", GetConsoleCommandHistoryA(&bytes, room, narrow(exe)));
        r.line("  {x}", .{bytes[0..@max(m, 4)]});
    }
}

fn settings(r: *Report) void {
    for ([_][3]u32{ .{ 5, 3, 1 }, .{ 40000, 3, 0 }, .{ 5, 40000, 0 }, .{ 5, 3, 2 } }) |s| {
        var h: console.CONSOLE_HISTORY_INFO = .{ .cbSize = @sizeOf(console.CONSOLE_HISTORY_INFO), .HistoryBufferSize = s[0], .NumberOfHistoryBuffers = s[1], .dwFlags = s[2] };
        r.line("set {any}", .{s});
        r.check("  set", kernel32.SetConsoleHistoryInfo(&h));
        info(r, "  now");
    }
    list(r, "of five");
    r.check("fewer", SetConsoleNumberOfCommandsW(2, exe.ptr));
    list(r, "of two");
    r.check("expunged", ExpungeConsoleCommandHistoryW(exe.ptr));
    list(r, "expunged");
}
