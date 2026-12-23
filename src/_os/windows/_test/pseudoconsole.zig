const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const pc = @import("../pseudoconsole.zig");
const Job = @import("../job.zig").Job;
const environment = @import("../environment.zig");

const kernel32 = win32.kernel32;
const gpa = std.testing.allocator;
const io = std.testing.io;

// cspell:ignore Uncancelable

// what runs in the consoles prints and ends, or ends at a line given; the job ends it all

/// Reads a console's output until it ends.
const Reader = struct {
    out: std.ArrayList(u8) = .empty,
    mutex: std.Io.Mutex = .init,

    fn run(self: *Reader, h: win32.foundation.HANDLE) void {
        var buf: [4096]u8 = undefined;
        while (true) {
            var n: u32 = 0;
            if (kernel32.ReadFile(h, &buf, buf.len, &n, null) == 0 or n == 0) return;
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
};

/// Runs `command_line` in a console, writing `input` to it, until its
/// output holds `want`; whether it did within a few seconds.
fn expectOutput(command_line: []const u8, input: []const u8, want: []const u8, env: ?[:0]const u16) !void {
    const job = try Job.create();
    defer job.close();
    const console = try pc.PseudoConsole.create(.{ .columns = 80, .rows = 25 });
    var reader: Reader = .{};
    defer reader.out.deinit(gpa);
    const thread = try std.Thread.spawn(.{}, Reader.run, .{ &reader, console.output });
    var closed = false;
    defer if (!closed) {
        console.close();
        thread.join();
    };
    const p = try console.spawn(gpa, command_line, null, job, env);
    defer p.close();
    if (input.len != 0) {
        var n: u32 = 0;
        try std.testing.expect(kernel32.WriteFile(console.input, input.ptr, @intCast(input.len), &n, null) != 0);
    }
    var found = false;
    for (0..500) |_| {
        if (reader.has(want)) {
            found = true;
            break;
        }
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    for (0..500) |_| {
        if (p.exitCode() != null) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    } else p.kill();
    console.close();
    thread.join();
    closed = true;
    if (!found) std.debug.print("console output: {s}\n", .{reader.out.items});
    try std.testing.expect(found);
    try std.testing.expectEqual(@as(?u32, 0), p.exitCode());
}

test "pseudo console: a program's output comes out of it" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    try expectOutput("cmd.exe /d /c echo riptide-pty", "", "riptide-pty", null);
}

test "pseudo console: a line typed into it reaches the program" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    try expectOutput("cmd.exe /d /v:on /c set /p x=? & echo got-!x!", "yes\r", "got-yes", null);
}

test "pseudo console: a program sees the environment given" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var base = try std.testing.environ.createMap(gpa);
    defer base.deinit();
    const block = try environment.block(gpa, &base, &.{.{ .name = "RSTD_PTY_TEST", .value = "env-given" }});
    defer gpa.free(block);
    try expectOutput("cmd.exe /d /c echo got-%RSTD_PTY_TEST%", "", "got-env-given", block);
}
