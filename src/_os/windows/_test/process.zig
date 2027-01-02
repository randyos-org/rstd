const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const process = rstd.windows.process;

const testing = std.testing;
const win32 = @import("win32");

test "process: this process runs, an ended one does not" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    try testing.expect(process.isRunning(win32.kernel32.GetCurrentProcessId()));
    const own = try process.programOf(testing.allocator, win32.kernel32.GetCurrentProcessId()) orelse return error.TestUnexpectedResult;
    defer testing.allocator.free(own);
    try testing.expect(std.mem.endsWith(u8, own, ".exe"));
    const io = testing.io;
    var child = try std.process.spawn(io, .{
        .argv = &.{ "cmd.exe", "/c", "exit 3" },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .create_no_window = true,
    });
    // zwanzig-disable-next-line optional-unwrap -- spawn returns a running child
    const pid = win32.kernel32.GetProcessId(child.id.?);
    _ = try child.wait(io);
    try testing.expect(!process.isRunning(pid));
    try testing.expectEqual(null, try process.programOf(testing.allocator, pid));
}

test "process: output and error output in one pipe, in the order they are written" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const io = testing.io;
    const out = win32.kernel32.GetStdHandle(.OUTPUT_HANDLE);
    var child = try process.spawnTogether(testing.allocator, io, .{
        .argv = &.{ "cmd.exe", "/c", "(echo one)& (echo two>&2)& (echo three)& (echo four>&2)& exit 3" },
        .stdin = .ignore,
        .create_no_window = true,
    });
    defer child.kill(io);
    // this process's own is back
    try testing.expectEqual(out, win32.kernel32.GetStdHandle(.OUTPUT_HANDLE));
    try testing.expect(child.stderr == null);
    var buf: [256]u8 = undefined;
    const file = child.stdout orelse return error.TestUnexpectedResult;
    var reader = file.readerStreaming(io, &buf);
    // it ends: no other process holds the write end
    const text = try reader.interface.allocRemaining(testing.allocator, .limited(4096));
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("one\r\ntwo\r\nthree\r\nfour\r\n", text);
    try testing.expectEqual(std.process.Child.Term{ .exited = 3 }, try child.wait(io));
}

test "process: starting one that is not there fails and gives the standard handles back" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const out = win32.kernel32.GetStdHandle(.OUTPUT_HANDLE);
    try testing.expectError(error.FileNotFound, process.spawnTogether(testing.allocator, testing.io, .{ .argv = &.{"rstd-no-such-program.exe"} }));
    try testing.expectEqual(out, win32.kernel32.GetStdHandle(.OUTPUT_HANDLE));
}

test "process: one started alone has no console, and runs on its own" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const gpa = testing.allocator;
    try testing.expectError(error.CannotStart, process.startAlone(gpa, "rstd-no-such-program.exe", null));
    // it ends by itself
    const pid = try process.startAlone(gpa, "cmd.exe /d /c exit 0", "C:\\");
    for (0..500) |_| {
        if (!process.isRunning(pid)) return;
        try testing.io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.TestTimedOut;
}
