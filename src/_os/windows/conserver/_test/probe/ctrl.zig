//! Probes of the programs of a console: their list, and Ctrl+C and
//! Ctrl+Break sent to some of them.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");

const kernel32 = win32.kernel32;
const threading = win32.system.threading;
const HANDLE = win32.foundation.HANDLE;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

var got: ?HANDLE = null;
var events: [3]u32 = @splat(0);

fn onCtrl(event: u32) callconv(.winapi) i32 {
    if (event < events.len) events[event] += 1;
    _ = kernel32.SetEvent(got);
    return 1;
}

fn listen() void {
    got = kernel32.CreateEventW(null, 0, 0, null);
    _ = kernel32.SetConsoleCtrlHandler(null, 0);
    _ = kernel32.SetConsoleCtrlHandler(onCtrl, 1);
}

/// `member EVENT`: says that it listens by the event, and ends with 10 and
/// the number of what it got.
pub fn member(arguments: [:0]const u16) void {
    listen();
    var handle: usize = 0;
    for (arguments) |u| handle = handle * 10 + (u - '0');
    _ = kernel32.SetEvent(@ptrFromInt(handle));
    if (kernel32.WaitForSingleObject(got, 10_000) != win32.foundation.WAIT_OBJECT_0) return kernel32.ExitProcess(9);
    for (events, 0..) |n, i| if (n != 0) kernel32.ExitProcess(@intCast(10 + i));
}

const Member = struct {
    process: HANDLE,
    id: u32,

    fn start(ready: ?HANDLE, group: bool) Member {
        var path: [512]u16 = undefined;
        var command: [600]u16 = undefined;
        const path_len = kernel32.GetModuleFileNameW(null, @ptrCast(&path), path.len);
        var digits: [20]u8 = undefined;
        const number = std.fmt.bufPrint(&digits, "{d}", .{@intFromPtr(ready)}) catch unreachable;
        var n: usize = 0;
        for ([_][]const u16{ L("\""), path[0..path_len], L("\" member ") }) |part| {
            @memcpy(command[n..][0..part.len], part);
            n += part.len;
        }
        for (number) |d| {
            command[n] = d;
            n += 1;
        }
        command[n] = 0;
        var startup = std.mem.zeroes(threading.STARTUPINFOW);
        startup.cb = @sizeOf(threading.STARTUPINFOW);
        var info = std.mem.zeroes(threading.PROCESS_INFORMATION);
        if (kernel32.CreateProcessW(null, @ptrCast(&command), null, null, 1, .{ .CREATE_NEW_PROCESS_GROUP = @intFromBool(group) }, null, null, &startup, &info) == 0) kernel32.ExitProcess(30);
        _ = kernel32.WaitForSingleObject(ready, 10_000);
        return .{ .process = info.hProcess.?, .id = info.dwProcessId };
    }

    fn end(self: Member, r: *Report, name: []const u8) void {
        if (kernel32.WaitForSingleObject(self.process, 2000) != win32.foundation.WAIT_OBJECT_0) return r.line("  {s} goes on", .{name});
        var code: u32 = 0;
        _ = kernel32.GetExitCodeProcess(self.process, &code);
        r.line("  {s} ended with {d}", .{ name, code });
    }
};

/// How often the probe itself got each, which may take a moment.
fn mine(r: *Report) void {
    _ = kernel32.WaitForSingleObject(got, 300);
    r.line("  mine {any}", .{events});
    events = @splat(0);
}

fn list(r: *Report, name: []const u8, room: u32, known: []const u32) void {
    var ids: [8]u32 = @splat(0);
    const n = kernel32.GetConsoleProcessList(&ids, room);
    r.line("{s}: {d} of {d}", .{ name, n, room });
    for (ids[0..@min(n, room)]) |id| {
        const at = for (known, 0..) |k, i| {
            if (k == id) break i;
        } else 99;
        r.line("  number {d}", .{at});
    }
}

pub fn run(r: *Report) void {
    listen();
    const me = kernel32.GetCurrentProcessId();
    var security: win32.security.SECURITY_ATTRIBUTES = .{ .nLength = @sizeOf(win32.security.SECURITY_ATTRIBUTES), .lpSecurityDescriptor = null, .bInheritHandle = 1 };
    const ready = kernel32.CreateEventW(&security, 0, 0, null);
    list(r, "alone", 8, &.{me});
    list(r, "no room", 0, &.{me});
    const a: Member = .start(ready, true);
    const b: Member = .start(ready, true);
    const known = [_]u32{ me, a.id, b.id };
    list(r, "three", 8, &known);
    list(r, "three", 3, &known);
    list(r, "three", 2, &known);
    r.check("break to one", kernel32.GenerateConsoleCtrlEvent(1, a.id));
    a.end(r, "first");
    mine(r);
    r.check("Ctrl+C to one", kernel32.GenerateConsoleCtrlEvent(0, b.id));
    b.end(r, "second");
    mine(r);
    const c: Member = .start(ready, false);
    r.check("Ctrl+C to all", kernel32.GenerateConsoleCtrlEvent(0, 0));
    c.end(r, "third");
    mine(r);
    r.check("to one that ended", kernel32.GenerateConsoleCtrlEvent(1, a.id));
    r.check("to no group", kernel32.GenerateConsoleCtrlEvent(1, 4));
    r.check("no event", kernel32.GenerateConsoleCtrlEvent(7, 0));
    mine(r);
    list(r, "alone again", 8, &.{me});
}
