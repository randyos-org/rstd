//! A program of the tests' own (`child.zig`), with no window and in a job
//! that ends with the test, in consoles this process serves.
const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const Screen = @import("../../../../vt/Screen.zig");
const conpty = @import("../../conpty.zig");
const Job = @import("../../job.zig").Job;
const Server = @import("../Server.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;
const io = std.testing.io;
const kernel32 = win32.kernel32;

const has_child = sysinfo.target.os.tag == .windows and sysinfo.target.cpu.arch == .x86_64;
const child = if (has_child) @import("rstd_conserver_child") else struct {
    const path = "";
};

const columns = 40;

/// A served console with its screen, and one program in it.
const Run = struct {
    screen: Screen,
    lock: std.Io.Mutex = .init,
    job: Job,
    server: *Server,
    process: conpty.Process,

    fn start(self: *Run, comptime mode: []const u8) !void {
        self.* = .{ .screen = try Screen.init(gpa, columns, 10, 0), .job = undefined, .server = undefined, .process = undefined };
        errdefer self.screen.deinit();
        self.job = try Job.create();
        errdefer self.job.close();
        self.server = try Server.create(gpa, .{ .io = io, .screen = &self.screen, .lock = &self.lock });
        errdefer self.server.destroy();
        self.process = try self.server.spawn(gpa, "\"" ++ child.path ++ "\" " ++ mode, null, self.job, null);
    }

    fn end(self: *Run) void {
        self.server.destroy();
        self.job.close();
        self.process.close();
        self.screen.deinit();
    }

    /// The row's text, its trailing blanks off.
    fn row(self: *Run, buf: []u8, r: u16) ![]const u8 {
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        var n: usize = 0;
        for (self.screen.row(r)) |cell| {
            if (cell.part == .right) continue;
            n += try std.unicode.utf8Encode(if (cell.char == 0) ' ' else cell.char, buf[n..]);
        }
        return std.mem.trimEnd(u8, buf[0..n], " ");
    }

    fn expectRows(self: *Run, rows: []const []const u8) !void {
        var buf: [columns * 4]u8 = undefined;
        for (rows, 0..) |want, r| try std.testing.expectEqualStrings(want, try self.row(&buf, @intCast(r)));
    }

    fn waitForRow(self: *Run, r: u16, want: []const u8) !void {
        var buf: [columns * 4]u8 = undefined;
        for (0..500) |_| {
            if (std.mem.eql(u8, want, try self.row(&buf, r))) return;
            try io.sleep(.fromMilliseconds(10), .awake);
        }
        return error.TestTimedOut;
    }

    fn exitCode(self: *Run) !?u32 {
        if (kernel32.WaitForSingleObject(self.process.handle, 15_000) != win32.foundation.WAIT_OBJECT_0) return error.TestTimedOut;
        return self.process.exitCode();
    }

    /// Lets the server end with its last program.
    fn finish(self: *Run) !void {
        try expectEqual(0, try self.exitCode());
        self.server.release();
        self.server.join();
        try expectEqual(0, self.server.console.clients.list.items.len);
    }
};

const output_rows = [_][]const u8{ "", "  raw \u{E9}", "wide \u{1F600}\u{20AC}|", "opened" };

test "conserver server: a program's output is in the screen" {
    if (!has_child) return error.SkipZigTest;
    var run: Run = undefined;
    try run.start("output");
    defer run.end();
    try run.finish();
    try run.expectRows(&output_rows);
}

test "conserver server: two consoles at once, a program's own program, and Ctrl+C" {
    if (!has_child) return error.SkipZigTest;
    var a: Run = undefined;
    try a.start("ctrl");
    defer a.end();
    var b: Run = undefined;
    try b.start("tree");
    defer b.end();
    try a.waitForRow(0, "ready");
    try b.finish();
    try b.expectRows(&(output_rows ++ .{"tree done"}));
    // the other console's program got nothing of it
    try a.expectRows(&.{ "ready", "" });
    try expectEqual(1, a.server.signal(.c));
    try a.finish();
    try a.expectRows(&.{ "ready", "got Ctrl+C" });
}

test "conserver server: ending it under a program that writes" {
    if (!has_child) return error.SkipZigTest;
    var run: Run = undefined;
    try run.start("flood");
    var ended = false;
    defer if (!ended) run.end();
    try run.waitForRow(0, "ready");
    run.server.destroy();
    // the console is gone for it, and the job ends what is left
    const code = run.exitCode();
    run.job.close();
    run.process.close();
    run.screen.deinit();
    ended = true;
    try expectEqual(9, try code);
}

test "conserver server: a program is told that the terminal closes" {
    if (!has_child) return error.SkipZigTest;
    var run: Run = undefined;
    try run.start("close");
    defer run.end();
    try run.waitForRow(0, "ready");
    run.server.hangUp();
    try expectEqual(12, try run.exitCode());
    // it could still write
    try run.expectRows(&.{ "ready", "closing" });
}

test "conserver server: its size changes under a program that writes" {
    if (!has_child) return error.SkipZigTest;
    var run: Run = undefined;
    try run.start("flood");
    defer run.end();
    try run.waitForRow(0, "ready");
    for (0..100) |i| try run.server.resize(@intCast(20 + i % 23), @intCast(4 + i % 7));
    try run.server.resize(columns, 5);
    run.lock.lockUncancelable(io);
    defer run.lock.unlock(io);
    try expectEqual(5, run.screen.rows);
    try expectEqual(columns, run.screen.row(0).len);
}
