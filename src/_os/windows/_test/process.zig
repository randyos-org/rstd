const std = @import("std");
const sysinfo = @import("builtin");
const process = @import("../process.zig");

const testing = std.testing;
const win32 = @import("win32");

test "process: this process runs, an ended one does not" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    try testing.expect(process.isRunning(win32.kernel32.GetCurrentProcessId()));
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
}
