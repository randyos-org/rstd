//! The program the demon's tests debug: a console program that opens no
//! window, reads no input, and exits on its own within seconds. Its
//! command line's last word picks what it does:
//! - `exit`: exits with 7.
//! - `poke`: says where a variable is with `OutputDebugStringA`, waits up
//!   to five seconds for the debugger to write it, and exits with it.
//! - `loop`: waits five seconds and exits with 3.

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

fn never() bool {
    return false;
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
    if (std.mem.endsWith(u8, cmd, "loop")) {
        waitFor(5000, never);
        std.process.exit(3);
    }
    std.process.exit(7);
}
