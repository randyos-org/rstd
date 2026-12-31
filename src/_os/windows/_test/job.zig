const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const job_mod = @import("../job.zig");
const ProcessIter = @import("../demon/ProcessIter.zig");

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

/// The process ID of the program `name` in `job`, once it runs.
fn idOf(job: job_mod.Job, name: []const u8) !u32 {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (0..1000) |_| {
        const ids = try job.processIds(arena.allocator());
        var it: ProcessIter = .init();
        defer it.deinit();
        while (try it.next(arena.allocator())) |p| {
            if (std.mem.findScalar(u32, ids, @intCast(p.pid)) != null and std.ascii.eqlIgnoreCase(p.name, name)) return @intCast(p.pid);
        }
        kernel32.Sleep(10);
    }
    return error.NoProcess;
}

fn endedIn(process: win32.foundation.HANDLE, ms: u32) bool {
    return kernel32.WaitForSingleObject(process, ms) != .WAIT_TIMEOUT;
}

test "job: one process split off outlives the closing, and the others end with it" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const io = testing.io;
    // the parent split off takes the program it started along
    for ([_]bool{ true, false }) |split_child| {
        var parent = try std.process.spawn(io, .{
            .argv = &.{ "cmd.exe", "/c", "ping -n 30 127.0.0.1" },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
            .create_no_window = true,
            .start_suspended = true,
        });
        defer parent.kill(io);
        const outer: job_mod.Job = try .create();
        defer outer.close();
        const job: job_mod.Job = try .create();
        var open = true;
        defer if (open) job.close();
        // zwanzig-disable-next-line optional-unwrap -- spawn returns a running child
        const process = parent.id.?;
        try outer.assign(process);
        try job.assign(process);
        job_mod.resumeThread(parent.thread_handle);
        const child_id = try idOf(job, "ping.exe");
        const child = kernel32.OpenProcess(.{ .SYNCHRONIZE = 1, .QUERY_LIMITED_INFORMATION = 1 }, 0, child_id) orelse return error.NoProcess;
        defer _ = kernel32.CloseHandle(child);
        try testing.expect(job.has(child));

        const held = try job.splitOff(testing.allocator, if (split_child) child_id else try idOf(job, "cmd.exe"));
        defer testing.allocator.free(held);
        try testing.expectEqual(@as(usize, if (split_child) 1 else 0), held.len);
        open = false;
        job.close();
        try testing.expect(!endedIn(process, 300));
        for (held) |j| j.close();
        try testing.expectEqual(split_child, endedIn(process, if (split_child) 10_000 else 300));
        try testing.expect(!endedIn(child, 300));
    }
}
