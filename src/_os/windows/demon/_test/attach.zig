//! Attaching to and detaching from the tests' program (`debuggee.zig`),
//! started on its own without a window in the harness's job: let go while
//! stopped by a halt or by breakpoints its threads hit, it goes on and
//! ends as it does without a debugger.

const std = @import("std");
const win32 = @import("win32");
const debuggee = @import("rstd_demon_debuggee");
const demon = @import("../../../../demon/__root__.zig");
const Demon = @import("../Demon.zig");
const job_mod = @import("../../job.zig");
const Harness = @import("demon.zig").Harness;

const testing = std.testing;
const kernel32 = win32.kernel32;
const threading = win32.system.threading;
const vmem = win32.system.memory;
const HANDLE = win32.foundation.HANDLE;

/// A program started without a debugger, and the event it ends at.
const Program = struct {
    pid: u32,
    handle: HANDLE,
    event: HANDLE,

    /// Starts `signal` in the job, and waits until it runs.
    fn start(job: job_mod.Job) !Program {
        return startFrom(job, debuggee.path);
    }

    /// `start`, for one of the program's builds.
    fn startFrom(job: job_mod.Job, path: []const u8) !Program {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const cmd = try std.unicode.utf8ToUtf16LeAllocZ(a, try a.print("\"{s}\" signal", .{path}));
        var startup = std.mem.zeroes(threading.STARTUPINFOW);
        startup.cb = @sizeOf(threading.STARTUPINFOW);
        var info = std.mem.zeroes(threading.PROCESS_INFORMATION);
        if (kernel32.CreateProcessW(null, cmd.ptr, null, null, 0, .{ .CREATE_NO_WINDOW = 1, .CREATE_SUSPENDED = 1 }, null, null, &startup, &info) == 0) return error.CannotStart;
        const h = info.hProcess orelse return error.CannotStart;
        const thread = info.hThread orelse return error.CannotStart;
        defer _ = kernel32.CloseHandle(thread);
        errdefer _ = kernel32.CloseHandle(h);
        job.assign(h) catch |err| {
            _ = kernel32.TerminateProcess(h, 1);
            return err;
        };
        job_mod.resumeThread(thread);
        const name = try a.printSentinel("rstd-demon-{d}", .{info.dwProcessId}, 0);
        for (0..1000) |_| {
            if (kernel32.OpenEventA(.{ .EVENT_MODIFY_STATE = 1 }, 0, name.ptr)) |e| return .{ .pid = info.dwProcessId, .handle = h, .event = e };
            kernel32.Sleep(10);
        }
        return error.NoEvent;
    }

    fn deinit(p: Program) void {
        _ = kernel32.CloseHandle(p.event);
        _ = kernel32.CloseHandle(p.handle);
    }

    /// The exit code once told to end.
    fn end(p: Program) !u32 {
        _ = kernel32.SetEvent(p.event);
        if (kernel32.WaitForSingleObject(p.handle, 10_000) != .NO_ERROR) return error.StillRuns;
        var code: u32 = 0;
        _ = kernel32.GetExitCodeProcess(p.handle, &code);
        return code;
    }
};

/// Where `Sleep` is, the same in every process.
fn sleepVaddr() !u64 {
    const dll = kernel32.GetModuleHandleA("kernel32.dll") orelse return error.NoSleep;
    return @intFromPtr(kernel32.GetProcAddress(dll, "Sleep") orelse return error.NoSleep);
}

/// The debugger's word
/// that the process is let go: its end, with nothing
/// left to run.
fn expectGone(h: *Harness) !void {
    const arena = h.arena_state.allocator();
    const evs = try h.d.run(arena, .{});
    try testing.expect(evs.len >= 3);
    try testing.expectEqual(demon.EventKind.exit_process, evs[evs.len - 1].kind);
    const none = try h.d.run(arena, .{});
    try testing.expectEqual(demon.ErrorKind.not_attached, none[0].error_kind);
}

test "demon: attach to a program, then detach, and it goes on" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = try Program.start(h.job);
    defer p.deinit();
    try h.d.attach(p.pid);
    var seen: std.ArrayList(demon.Event) = .empty;
    _ = try h.runUntil(.{}, .handshake_complete, &seen);
    var threads: usize = 0;
    for (seen.items) |e| {
        if (e.kind == .create_thread) threads += 1;
    }
    try testing.expect(threads >= 4);
    try testing.expect(try h.d.detach(h.process));
    try expectGone(&h);
    try testing.expectEqual(@as(u32, 21), try p.end());
}

test "demon: attach to a 32-bit program, halt it, then detach, and it goes on" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = try Program.startFrom(h.job, debuggee.path_x86);
    defer p.deinit();
    try h.d.attach(p.pid);
    var seen: std.ArrayList(demon.Event) = .empty;
    _ = try h.runUntil(.{}, .handshake_complete, &seen);
    for (seen.items) |e| if (e.kind == .create_thread) try testing.expect(e.arch == .x86 and e.stack_pointer != 0);
    try testing.expect(h.d.halt(0, 0));
    seen.clearRetainingCapacity();
    _ = try h.runUntil(.{}, .halt, &seen);
    for (seen.items) |e| try testing.expect(e.kind != .trap and e.kind != .handshake_complete);
    try testing.expect(try h.d.detach(h.process));
    try expectGone(&h);
    try testing.expectEqual(@as(u32, 21), try p.end());
}

test "demon: a detach takes out the code halts run, and no halt comes after it" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = try Program.start(h.job);
    defer p.deinit();
    try h.d.attach(p.pid);
    _ = try h.runUntil(.{}, .handshake_complete, null);
    try testing.expect(h.d.halt(0, 0));
    _ = try h.runUntil(.{}, .halt, null);
    const at = (h.d.entities.fromHandle(h.process) orelse return error.NoProcess).injection_address;
    try testing.expect(at != 0);
    try testing.expect(try h.d.detach(h.process));
    try testing.expect(!h.d.halt(0, 0));
    var info: vmem.MEMORY_BASIC_INFORMATION = undefined;
    try testing.expect(kernel32.VirtualQueryEx(p.handle, @ptrFromInt(at), &info, @sizeOf(vmem.MEMORY_BASIC_INFORMATION)) != 0);
    try testing.expect(info.State.FREE == 1);
    try expectGone(&h);
    try testing.expectEqual(@as(u32, 21), try p.end());
}

test "demon: a program detached from at a breakpoint goes on" {
    const sleep = try sleepVaddr();
    for (0..8) |_| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        const p = try Program.start(h.job);
        defer p.deinit();
        try h.d.attach(p.pid);
        _ = try h.runUntil(.{}, .handshake_complete, null);
        // every thread of the program's calls it
        const traps = [_]demon.Trap{.{ .process = h.process, .vaddr = sleep, .id = 5 }};
        const hit = try h.runUntil(.{ .traps = &traps }, .breakpoint, null);
        try testing.expectEqual(@as(u64, 5), hit.user_data);
        try testing.expect(try h.d.detach(h.process));
        try expectGone(&h);
        try testing.expectEqual(@as(u32, 21), try p.end());
    }
}

test "demon: a program halted and detached from is attached to again" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = try Program.start(h.job);
    defer p.deinit();
    for (0..2) |_| {
        h.process = .zero;
        try h.d.attach(p.pid);
        _ = try h.runUntil(.{}, .handshake_complete, null);
        try testing.expect(h.d.halt(0, 0));
        _ = try h.runUntil(.{}, .halt, null);
        try testing.expect(try h.d.detach(h.process));
        try expectGone(&h);
    }
    try testing.expectEqual(@as(u32, 21), try p.end());
}

test "demon: one program let go of two, the other still debugged" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = try Program.start(h.job);
    defer p.deinit();
    const q = try Program.start(h.job);
    defer q.deinit();
    try h.d.attach(p.pid);
    _ = try h.runUntil(.{}, .handshake_complete, null);
    const first = h.process;
    h.process = .zero;
    try h.d.attach(q.pid);
    _ = try h.runUntil(.{}, .handshake_complete, null);
    const second = h.process;
    try testing.expect(!first.eql(second));

    // both have threads at the trap when one is let go
    const at = try sleepVaddr();
    const traps = [_]demon.Trap{ .{ .process = first, .vaddr = at, .id = 1 }, .{ .process = second, .vaddr = at, .id = 2 } };
    _ = try h.runUntil(.{ .traps = &traps }, .breakpoint, null);
    try testing.expect(try h.d.detach(first));
    const gone = try h.runUntil(.{}, .exit_process, null);
    try testing.expect(gone.process.eql(first));
    try testing.expectEqual(@as(u32, 21), try p.end());

    const hit = try h.runUntil(.{ .traps = traps[1..] }, .breakpoint, null);
    try testing.expect(hit.process.eql(second));
    try testing.expect(try h.d.detach(second));
    try expectGone(&h);
    try testing.expectEqual(@as(u32, 21), try q.end());
}

test "demon: a process that cannot be attached to says why" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const p = try Program.start(h.job);
    defer p.deinit();
    try h.d.attach(p.pid);
    _ = try h.runUntil(.{}, .handshake_complete, null);
    // debugged already
    try testing.expectError(error.NotRunning, h.d.attach(p.pid));
    try testing.expect(try h.d.detach(h.process));
    try expectGone(&h);
    _ = try p.end();
    // ended, its ID held by the handle still open
    try testing.expect(if (h.d.attach(p.pid)) false else |_| true);
    try testing.expect(!try h.d.detach(h.process));
}
