//! Tests: programs in the system's pseudo terminal, each printing and ending
//! or waiting for a line until it is ended, on Windows' own console host and
//! the packaged one. On Windows only so far; the POSIX back end is
//! compile-checked.
const std = @import("std");
const sysinfo = @import("builtin");
const pty = @import("../__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;

const child = if (sysinfo.target.os.tag == .windows and sysinfo.target.cpu.arch == .x86_64) @import("rstd_conpty_child") else struct {
    const has_host = false;
};

/// The hosts there are here: Windows' own, and the packaged one where the
/// build fetched it.
const hosts: []const pty.Options = if (child.has_host)
    &.{ .{ .host = .system }, .{ .host = .packaged, .host_folder = child.host_folder } }
else
    &.{.{ .host = .system }};

const Reader = struct {
    p: *pty.Pty,
    out: std.ArrayList(u8) = .empty,
    mutex: std.Io.Mutex = .init,

    fn run(self: *Reader) void {
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = self.p.read(&buf);
            if (n == 0) return;
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.out.appendSlice(gpa, buf[0..n]) catch return;
        }
    }

    fn has(self: *Reader, s: []const u8) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return std.mem.find(u8, self.out.items, s) != null;
    }

    fn waitFor(self: *Reader, s: []const u8) !bool {
        for (0..500) |_| {
            if (self.has(s)) return true;
            try io.sleep(.fromMilliseconds(10), .awake);
        }
        return false;
    }
};

/// A terminal running `command_line`, its output read on a thread.
const Running = struct {
    p: pty.Pty,
    reader: Reader,
    thread: std.Thread,

    fn start(self: *Running, options: pty.Options, command_line: []const u8, env: ?pty.Env) !void {
        self.p = try .openWith(.{ .columns = 60, .rows = 10 }, options);
        errdefer self.p.close();
        try self.p.spawn(gpa, command_line, null, env);
        self.reader = .{ .p = &self.p };
        self.thread = try std.Thread.spawn(.{}, Reader.run, .{&self.reader});
    }

    /// Ends it all; the reader ends with the output.
    fn stop(self: *Running) void {
        self.p.kill();
        self.p.hangUp();
        self.thread.join();
        self.p.close();
        self.reader.out.deinit(gpa);
    }
};

test "pty: a program's output, then its exit code" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    for (hosts) |options| {
        var r: Running = undefined;
        try r.start(options, "cmd.exe /d /c echo rstd-pty & exit 3", null);
        defer r.stop();
        try testing.expect(try r.reader.waitFor("rstd-pty"));
        r.p.wait();
        try testing.expectEqual(@as(?u32, 3), r.p.exitCode());
    }
}

test "pty: a line written reaches the program; a resize; kill ends one that waits" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    for (hosts) |options| {
        var r: Running = undefined;
        try r.start(options, "cmd.exe /d /v:on /c set /p x=? & echo got-!x! & set /p y=?", null);
        defer r.stop();
        r.p.resize(.{ .columns = 80, .rows = 20 });
        try r.p.write("yes\r");
        try testing.expect(try r.reader.waitFor("got-yes"));
        try testing.expectEqual(@as(?u32, null), r.p.exitCode());
        r.p.kill();
        r.p.wait();
        try testing.expect(r.p.exitCode() != null);
    }
}

test "pty: the environment given" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var base = try testing.environ.createMap(gpa);
    defer base.deinit();
    for (hosts) |options| {
        var r: Running = undefined;
        try r.start(options, "cmd.exe /d /c echo got-%RSTD_PTY_VAR%", .{ .base = &base, .changes = &.{.{ .name = "RSTD_PTY_VAR", .value = "given" }} });
        defer r.stop();
        try testing.expect(try r.reader.waitFor("got-given"));
    }
}

test "pty: a second program on one terminal is refused" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    for (hosts) |options| {
        var r: Running = undefined;
        try r.start(options, "cmd.exe /d /c echo once", null);
        defer r.stop();
        try testing.expectError(error.AlreadyStarted, r.p.spawn(gpa, "cmd.exe /d /c echo twice", null, null));
    }
}

test "pty: the packaged host is refused without its files, and not needed" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const size: pty.Size = .{ .columns = 60, .rows = 10 };
    const nowhere = "rstd-no-such-folder";
    try testing.expectError(error.CannotOpen, pty.Pty.openWith(size, .{ .host = .packaged, .host_folder = nowhere }));
    var p = try pty.Pty.openWith(size, .{ .host_folder = nowhere });
    defer p.close();
    try testing.expectEqual(pty.Host.system, p.host());
}

test "pty: every call compiles" {
    // the POSIX back end, which the tests above do not run, is checked here
    if (pty.has_pty) testing.refAllDecls(pty.Pty);
}
