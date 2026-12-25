//! What the engine's tests share: the program debugged and its source.

const std = @import("std");
const win32 = @import("win32");
const paths = @import("rstd_dbgeng_debuggee");
const Engine = @import("../Engine.zig");

const HANDLE = win32.foundation.HANDLE;
const kernel32 = win32.kernel32;
const testing = std.testing;
const source_text = @embedFile("debuggee.c");

pub const Bits = enum { x64, x86 };

/// The program's path, in `a`.
pub fn program(a: std.mem.Allocator, bits: Bits) ![]const u8 {
    const p = switch (bits) {
        .x64 => paths.path,
        .x86 => paths.path_x86,
    };
    return std.Io.Dir.cwd().realPathFileAlloc(testing.io, p, a);
}

/// The source as a client names it: its own path here, whatever its case.
pub const source = paths.source;

/// The line `// mark: name` is on.
pub fn mark(comptime name: []const u8) u32 {
    const at = std.mem.find(u8, source_text, "// mark: " ++ name ++ "\n") orelse unreachable;
    return @intCast(1 + std.mem.countScalar(u8, source_text[0..at], '\n'));
}

/// What the program writes: the test's own output is the test runner's.
pub const Pipe = struct {
    read: ?HANDLE = null,
    write: ?HANDLE = null,

    pub fn open() !Pipe {
        var p: Pipe = .{};
        if (kernel32.CreatePipe(&p.read, &p.write, null, 1 << 16) == 0) return error.NoPipe;
        return p;
    }

    pub fn close(p: *Pipe) void {
        _ = kernel32.CloseHandle(p.read);
        _ = kernel32.CloseHandle(p.write);
    }

    /// What is there, in `a`.
    pub fn take(p: *Pipe, a: std.mem.Allocator) ![]const u8 {
        var n: u32 = 0;
        if (kernel32.PeekNamedPipe(p.read, null, 0, null, &n, null) == 0) return error.NoPipe;
        const buf = try a.alloc(u8, n);
        var got: u32 = 0;
        if (n != 0 and kernel32.ReadFile(p.read, buf.ptr, n, &got, null) == 0) return error.NoPipe;
        return buf[0..got];
    }
};

pub const Run = struct {
    arena: std.heap.ArenaAllocator,
    e: Engine,
    pipe: Pipe,

    pub fn start(bits: Bits, what: []const u8) !Run {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        var e = try Engine.init(testing.allocator);
        errdefer e.deinit();
        const path = try program(a, bits);
        var pipe: Pipe = try .open();
        errdefer pipe.close();
        try e.launch(.{}, .{ .program = path, .command_line = try a.print("\"{s}\" {s}", .{ path, what }), .output = pipe.write });
        return .{ .arena = arena, .e = e, .pipe = pipe };
    }

    pub fn deinit(r: *Run) void {
        r.e.deinit();
        r.pipe.close();
        r.arena.deinit();
    }

    /// The next stop, within ten seconds.
    pub fn stop(r: *Run) !Engine.Stop {
        for (0..100) |_| {
            const s = try r.e.wait(r.arena.allocator(), 100);
            if (s != .running) return s;
        }
        return error.NeverStopped;
    }

    pub fn go(r: *Run, how: Engine.Resume) !Engine.Stop {
        try r.e.go(how, null);
        return r.stop();
    }

    /// The line and function `thread` is at.
    pub fn at(r: *Run, thread: u32) !Engine.Frame {
        const frames = try r.e.stack(thread);
        return if (frames.len == 0) error.NoFrames else frames[0];
    }
};
