//! What the program debugged reads and writes: nothing, and a pipe whose
//! read end is polled between waits for the engine.

const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const HANDLE = win32.foundation.HANDLE;
const kernel32 = win32.kernel32;
const fs = win32.storage.file_system;
const Program = @This();

read: ?HANDLE = null,
write: ?HANDLE = null,
input: ?HANDLE = null,
/// The first bytes of a character whose others are still to come.
rest: [4]u8 = undefined,
rest_len: usize = 0,

pub fn open() error{NoPipe}!Program {
    var p: Program = .{};
    if (kernel32.CreatePipe(&p.read, &p.write, null, 1 << 16) == 0) return error.NoPipe;
    errdefer p.close();
    const generic_read: u32 = 0x80000000;
    const h = kernel32.CreateFileW(std.unicode.utf8ToUtf16LeStringLiteral("NUL"), @bitCast(generic_read), .{ .READ = 1, .WRITE = 1 }, null, fs.OPEN_EXISTING, .{}, null);
    if (h == win32.foundation.INVALID_HANDLE_VALUE) return error.NoPipe;
    p.input = h;
    return p;
}

pub fn close(p: *Program) void {
    p.lent();
    if (p.read) |h| _ = kernel32.CloseHandle(h);
    p.read = null;
}

/// The program has its ends of its own: these are closed.
pub fn lent(p: *Program) void {
    for ([_]*?HANDLE{ &p.write, &p.input }) |h| {
        if (h.*) |x| _ = kernel32.CloseHandle(x);
        h.* = null;
    }
}

/// What it wrote since the last call, in `a`, a character cut in two left
/// for the next.
pub fn take(p: *Program, a: Allocator) Allocator.Error![]const u8 {
    const read = p.read orelse return "";
    var n: u32 = 0;
    if (kernel32.PeekNamedPipe(read, null, 0, null, &n, null) == 0 or n == 0) return "";
    const buf = try a.alloc(u8, p.rest_len + n);
    @memcpy(buf[0..p.rest_len], p.rest[0..p.rest_len]);
    var got: u32 = 0;
    _ = kernel32.ReadFile(read, buf[p.rest_len..].ptr, n, &got, null);
    const all = buf[0 .. p.rest_len + got];
    p.rest_len = cut(all);
    @memcpy(p.rest[0..p.rest_len], all[all.len - p.rest_len ..]);
    return all[0 .. all.len - p.rest_len];
}

/// How many bytes at the end of `text` begin a character of UTF-8 that
/// goes on after them.
fn cut(text: []const u8) usize {
    for (1..@as(usize, @min(text.len, 3)) + 1) |back| {
        const c = text[text.len - back];
        if (c & 0xc0 == 0x80) continue;
        const len = std.unicode.utf8ByteSequenceLength(c) catch return 0;
        return if (len > back) back else 0;
    }
    return 0;
}

test cut {
    try std.testing.expectEqual(0, cut("plain"));
    try std.testing.expectEqual(0, cut("\u{e9}"));
    try std.testing.expectEqual(2, cut("a\xe2\x82"));
    try std.testing.expectEqual(0, cut("\x82"));
}
