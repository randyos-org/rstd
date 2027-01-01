//! The console calls on the programs attached: which they are, and Ctrl+C
//! and Ctrl+Break sent to them by one of them. Learned from
//! microsoft/terminal's `src/server/ApiDispatchersInternal.cpp`.
const std = @import("std");
const win32 = @import("win32");
const bodies = @import("bodies.zig");
const messages = @import("messages.zig");
const Console = @import("Console.zig");
const Request = @import("Request.zig");

const kernel32 = win32.kernel32;
const threading = win32.system.threading;
const Status = messages.Status;

/// The IDs, or how many there are where there is no room for all.
pub fn getProcessList(console: *Console, request: *Request, gpa: std.mem.Allocator) Request.DataError!Status {
    const out = try request.output(gpa);
    const ids: []u32 = @ptrCast(out[0 .. out.len & ~@as(usize, 3)]);
    const all = console.clients.list.items.len;
    request.body(bodies.ProcessList).count = @intCast(all);
    if (all <= ids.len) request.answer.information = console.clients.ids(0, ids) * @sizeOf(u32);
    return .success;
}

/// To all of the console for the group 0. It is sent once the lock is let
/// go.
pub fn generateCtrlEvent(console: *Console, request: *Request) Status {
    const body = request.body(bodies.CtrlEvent);
    var process: ?u32 = null;
    if (body.group != 0 and !console.clients.hasGroup(body.group)) {
        // one just started leads its group before it is attached itself
        const parent = parentOf(body.group) orelse return .invalid_parameter;
        if (!console.clients.hasProcess(parent)) return .invalid_parameter;
        process = body.group;
    }
    console.generated = .{
        .event = switch (body.event) {
            0 => .c,
            1 => .@"break",
            // there are no others to generate, which is no error
            else => return .success,
        },
        .group = body.group,
        .process = process,
    };
    return .success;
}

fn parentOf(id: u32) ?u32 {
    const process = kernel32.OpenProcess(.{ .QUERY_LIMITED_INFORMATION = 1 }, 0, id) orelse return null;
    defer _ = kernel32.CloseHandle(process);
    // `PROCESS_BASIC_INFORMATION`, whose last is the parent's ID
    var info: [6]usize = undefined;
    if (win32.ntdll.NtQueryInformationProcess(process, .BasicInformation, &info, @sizeOf(@TypeOf(info)), null) != .SUCCESS) return null;
    return @truncate(info[5]);
}
