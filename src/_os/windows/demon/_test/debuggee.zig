//! The program the demon's tests debug: a console program that opens no
//! window, reads no input, and exits on its own within seconds. Its
//! command line's last word picks what it does:
//! - `exit`: exits with 7.
//! - `poke`: says where a variable is with `OutputDebugStringA`, waits up
//!   to five seconds for the debugger to write it, and exits with it.
//! - `say`: three debug strings, then exits with 5.
//! - `raise`: raises an exception it does not handle, then exits with 9.
//! - `loop`: waits five seconds and exits with 3.
//! - `signal`: four threads sleep a little over and over; exits with 21
//!   once the event `rstd-demon-<its ID>` is set, with 3 after 20 seconds.
//! - `"PROGRAM" start`: starts PROGRAM with `exit`, and exits with its code
//!   and 10.

const std = @import("std");
const win32 = @import("win32");

const kernel32 = win32.kernel32;

var poked: u32 = 0;

fn waitFor(ms: u64, done: *const fn () bool) void {
    const end = kernel32.GetTickCount64() + ms;
    while (kernel32.GetTickCount64() < end and !done()) kernel32.Sleep(10);
}

fn wasPoked() bool {
    const p: *volatile u32 = &poked;
    return p.* != 0;
}

var signal: ?win32.foundation.HANDLE = null;

fn signaled() bool {
    return kernel32.WaitForSingleObject(signal, 0) == .NO_ERROR;
}

fn sleepOn() void {
    while (true) kernel32.Sleep(1);
}

fn never() bool {
    return false;
}

fn startAndWait(program: []const u8) u8 {
    var buf: [1024]u8 = undefined;
    const cmd = std.mem.printSentinel(&buf, "\"{s}\" exit", .{program}, 0) catch return 1;
    var startup = std.mem.zeroes(win32.system.threading.STARTUPINFOA);
    startup.cb = @sizeOf(win32.system.threading.STARTUPINFOA);
    var info = std.mem.zeroes(win32.system.threading.PROCESS_INFORMATION);
    if (kernel32.CreateProcessA(null, cmd.ptr, null, null, 0, .{}, null, null, &startup, &info) == 0) return 1;
    if (kernel32.WaitForSingleObject(info.hProcess, 10_000) != .NO_ERROR) return 2;
    var code: u32 = 0;
    _ = kernel32.GetExitCodeProcess(info.hProcess, &code);
    return @truncate(code + 10);
}

pub fn main() void {
    const cmd = std.mem.span(kernel32.GetCommandLineA() orelse std.process.exit(1));
    if (std.mem.endsWith(u8, cmd, "poke")) {
        var buf: [64]u8 = undefined;
        const s = std.mem.printSentinel(&buf, "rstd-demon-poke {x}", .{@intFromPtr(&poked)}, 0) catch std.process.exit(1);
        kernel32.OutputDebugStringA(s.ptr);
        waitFor(5000, wasPoked);
        const p: *volatile u32 = &poked;
        std.process.exit(@truncate(p.*));
    }
    if (std.mem.endsWith(u8, cmd, "say")) {
        for ([_][*:0]const u8{ "one", "two", "three" }) |s| kernel32.OutputDebugStringA(s);
        std.process.exit(5);
    }
    if (std.mem.endsWith(u8, cmd, "raise")) {
        kernel32.RaiseException(0xe0001234, 0, 0, null);
        std.process.exit(9);
    }
    if (std.mem.endsWith(u8, cmd, "loop")) {
        waitFor(5000, never);
        std.process.exit(3);
    }
    if (std.mem.endsWith(u8, cmd, "signal")) {
        var buf: [64]u8 = undefined;
        const name = std.mem.printSentinel(&buf, "rstd-demon-{d}", .{kernel32.GetCurrentProcessId()}, 0) catch std.process.exit(1);
        for (0..3) |_| {
            const t = std.Thread.spawn(.{}, sleepOn, .{}) catch std.process.exit(1);
            t.detach();
        }
        // the tests go on once it is there
        signal = kernel32.CreateEventA(null, 1, 0, name.ptr) orelse std.process.exit(1);
        waitFor(20_000, signaled);
        std.process.exit(if (signaled()) 21 else 3);
    }
    if (std.mem.endsWith(u8, cmd, "start")) {
        // "itself" "PROGRAM" start
        var parts = std.mem.splitScalar(u8, cmd, '"');
        for (0..3) |_| _ = parts.next();
        std.process.exit(startAndWait(parts.next() orelse ""));
    }
    std.process.exit(7);
}
