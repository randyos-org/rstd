//! Tests: rstd's own console server as the host of a `Pty`, whose programs
//! are the tests' own.
const std = @import("std");
const sysinfo = @import("builtin");
const ghostty = @import("../../vt/ghostty.zig");
const pty = @import("../__root__.zig");
const Screen = @import("../../vt/Screen.zig");

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;

const has_child = sysinfo.target.os.tag == .windows and sysinfo.target.cpu.arch == .x86_64 and ghostty.available;
const child = if (has_child) @import("rstd_conserver_child") else struct {
    const path = "";
};

/// A terminal, its screen as large as `Pty` says, and how often it was told.
const Terminal = struct {
    screen: Screen,
    lock: std.Io.Mutex = .init,
    changed: pty.Shared.Changed,
    told: std.atomic.Value(u32) = .init(0),
    p: pty.Pty,

    fn start(self: *Terminal, comptime mode: []const u8) !void {
        self.* = .{ .screen = try .init(gpa, 80, 24, 100), .changed = .{ .ctx = self, .func = count }, .p = undefined };
        errdefer self.screen.deinit();
        self.p = try .openWith(.{ .columns = 40, .rows = 10 }, .{ .host = .server, .shared = .{ .io = io, .screen = &self.screen, .lock = &self.lock, .changed = &self.changed } });
        errdefer self.p.close();
        try self.p.spawn(gpa, "\"" ++ child.path ++ "\" " ++ mode, null, null);
    }

    fn end(self: *Terminal) void {
        self.p.close();
        self.screen.deinit();
    }

    fn count(ctx: ?*anyopaque) void {
        const self: *Terminal = @ptrCast(@alignCast(ctx.?));
        _ = self.told.fetchAdd(1, .acq_rel);
    }

    /// Looks only when told that there is something to see.
    fn waitFor(self: *Terminal, r: u16, want: []const u8) !void {
        for (0..1000) |_| {
            if (self.changed.take() and self.says(r, want)) return;
            try io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    fn waitForReading(self: *Terminal, want: pty.Reading) !void {
        for (0..1000) |_| {
            if (self.p.reading() == want) return;
            try io.sleep(.fromMilliseconds(5), .awake);
        }
        return error.TestTimedOut;
    }

    fn says(self: *Terminal, r: u16, want: []const u8) bool {
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        for (want, self.screen.row(r)[0..want.len]) |w, cell| if (cell.char != w) return false;
        return true;
    }
};

test "pty server: keys and a size in, the screen out, and the end" {
    if (!has_child) return error.SkipZigTest;
    var t: Terminal = undefined;
    try t.start("ctrl");
    defer t.end();
    try testing.expectEqual(pty.Host.server, t.p.host());
    try testing.expectEqual(40, t.screen.columns);
    var buf: [8]u8 = undefined;
    try testing.expectEqual(0, t.p.read(&buf));
    try t.waitFor(0, "ready");
    const ids = try t.p.programs(gpa);
    defer gpa.free(ids);
    try testing.expectEqual(1, ids.len);
    t.p.resize(.{ .columns = 50, .rows = 12 });
    try testing.expect(t.changed.take());
    try testing.expectEqual(null, t.p.exitCode());
    try testing.expectError(error.AlreadyStarted, t.p.spawn(gpa, child.path, null, null));
    try t.p.write("\x03");
    try t.waitFor(1, "got Ctrl+C");
    t.p.wait();
    try testing.expectEqual(0, t.p.exitCode());
    t.p.hangUp();
    try testing.expectEqual(50, t.screen.columns);
}

test "pty server: whether a program waits for a line, or works after one" {
    if (!has_child) return error.SkipZigTest;
    var t: Terminal = undefined;
    try t.start("lines");
    defer t.end();
    try t.waitForReading(.now);
    try t.p.write("one\r");
    try t.waitForReading(.before);
    try t.waitForReading(.now);
}

test "pty server: a program that writes on and on tells once until it is looked at" {
    if (!has_child) return error.SkipZigTest;
    var t: Terminal = undefined;
    try t.start("flood");
    defer t.end();
    try io.sleep(.fromMilliseconds(300), .awake);
    try testing.expectEqual(1, t.told.load(.acquire));
    try t.waitFor(0, "ready");
    // killed, it ends the console, of which the view is told
    t.p.kill();
    t.p.wait();
    try testing.expect(t.p.exitCode() != null);
}

test "pty server: a view gets the lock again and again during one long write" {
    // optimized, the write is over before a thread is awake
    if (!has_child or sysinfo.optimize != .debug) return error.SkipZigTest;
    var t: Terminal = undefined;
    try t.start("bulk");
    defer t.end();
    // the write is 512 pieces, with the lock let go between them: the screen
    // is another at each look, where one held lock would show two or three
    var times: u32 = 0;
    var seen: u64 = 0;
    while (t.p.exitCode() == null) {
        t.lock.lockUncancelable(io);
        if (t.screen.version != seen) times += 1;
        seen = t.screen.version;
        t.lock.unlock(io);
    }
    try testing.expect(times > 4);
    try testing.expectEqual(0, t.p.exitCode());
}

test "pty server: not without a screen" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    try testing.expectError(error.CannotOpen, pty.Pty.openWith(.{ .columns = 40, .rows = 10 }, .{ .host = .server }));
}
