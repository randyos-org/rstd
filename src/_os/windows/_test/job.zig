const std = @import("std");
const sysinfo = @import("builtin");
const job_mod = @import("../job.zig");

const testing = std.testing;

test "job: a process started suspended in a job runs, and ends with the job" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const io = testing.io;
    var child = try std.process.spawn(io, .{
        .argv = &.{ "cmd.exe", "/c", "ping -n 30 127.0.0.1" },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .create_no_window = true,
        .start_suspended = true,
    });
    defer child.kill(io);
    const job: job_mod.Job = try .create();
    defer job.close();
    // zwanzig-disable-next-line optional-unwrap -- spawn returns a running child
    try job.assign(child.id.?);
    job_mod.resumeThread(child.thread_handle);
    job.terminate(7);
    const term = try child.wait(io);
    try testing.expectEqual(std.process.Child.Term{ .exited = 7 }, term);
}
