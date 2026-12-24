const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const job_mod = @import("../job.zig");

const testing = std.testing;
const kernel32 = win32.kernel32;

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

test "job: what a job let go holds outlives its closing, and a job not let go ends it" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const io = testing.io;
    for ([_]bool{ true, false }) |let_go| {
        var child = try std.process.spawn(io, .{
            .argv = &.{ "ping.exe", "-n", "30", "127.0.0.1" },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
            .create_no_window = true,
            .start_suspended = true,
        });
        defer child.kill(io);
        // zwanzig-disable-next-line optional-unwrap -- spawn returns a running child
        const process = child.id.?;
        {
            const job: job_mod.Job = try .create();
            defer job.close();
            try job.assign(process);
            job_mod.resumeThread(child.thread_handle);
            if (let_go) try job.letGo();
        }
        const ended = kernel32.WaitForSingleObject(process, if (let_go) 300 else 10_000) != .WAIT_TIMEOUT;
        try testing.expectEqual(!let_go, ended);
    }
}
