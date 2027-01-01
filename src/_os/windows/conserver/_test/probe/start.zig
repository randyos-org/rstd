//! Starts the tests' own program again, in the console of who asks.
const std = @import("std");
const win32 = @import("win32");

const advapi32 = win32.advapi32;
const kernel32 = win32.kernel32;
const security = win32.security;
const threading = win32.system.threading;
const HANDLE = win32.foundation.HANDLE;

pub const Process = struct {
    handle: HANDLE,
    id: u32,

    /// Its exit code once it ends; null for one that goes on.
    pub fn wait(self: Process, milliseconds: u32) ?u32 {
        if (kernel32.WaitForSingleObject(self.handle, milliseconds) != win32.foundation.WAIT_OBJECT_0) return null;
        var code: u32 = 0;
        _ = kernel32.GetExitCodeProcess(self.handle, &code);
        return code;
    }
};

pub const Options = struct {
    inherit: bool = false,
    group: bool = false,
    /// At a low integrity level.
    low: bool = false,
};

/// This program's token at the low level (S-1-16-4096).
fn lowToken() ?HANDLE {
    var own: ?HANDLE = null;
    if (advapi32.OpenProcessToken(kernel32.GetCurrentProcess(), .{ .DUPLICATE = 1, .QUERY = 1, .ADJUST_DEFAULT = 1, .ASSIGN_PRIMARY = 1 }, &own) == 0) return null;
    var token: ?HANDLE = null;
    if (advapi32.DuplicateTokenEx(own, .{}, null, .Impersonation, .Primary, &token) == 0) return null;
    var sid: security.SID = .{ .Revision = 1, .SubAuthorityCount = 1, .IdentifierAuthority = .{ .Value = .{ 0, 0, 0, 0, 0, 16 } }, .SubAuthority = .{4096} };
    var label: security.TOKEN_MANDATORY_LABEL = .{ .Label = .{ .Sid = @ptrCast(&sid), .Attributes = 0x20 } };
    if (advapi32.SetTokenInformation(token, .TokenIntegrityLevel, &label, @sizeOf(@TypeOf(label)) + @sizeOf(security.SID)) == 0) return null;
    return token;
}

/// Ends this program with 30 where it cannot be started.
pub fn start(arguments: []const u8, options: Options) Process {
    var path: [512]u16 = undefined;
    const path_len = kernel32.GetModuleFileNameW(null, @ptrCast(&path), path.len);
    var command: [700]u16 = undefined;
    command[0] = '"';
    @memcpy(command[1..][0..path_len], path[0..path_len]);
    command[1 + path_len] = '"';
    var n = path_len + 2;
    for (arguments) |c| {
        command[n] = c;
        n += 1;
    }
    command[n] = 0;
    var startup = std.mem.zeroes(threading.STARTUPINFOW);
    startup.cb = @sizeOf(threading.STARTUPINFOW);
    var info = std.mem.zeroes(threading.PROCESS_INFORMATION);
    const flags: threading.PROCESS_CREATION_FLAGS = .{ .CREATE_NEW_PROCESS_GROUP = @intFromBool(options.group) };
    const inherit: i32 = @intFromBool(options.inherit);
    const ok = if (options.low)
        advapi32.CreateProcessAsUserW(lowToken() orelse kernel32.ExitProcess(31), null, @ptrCast(&command), null, null, inherit, flags, null, null, &startup, &info)
    else
        kernel32.CreateProcessW(null, @ptrCast(&command), null, null, inherit, flags, null, null, &startup, &info);
    if (ok == 0) kernel32.ExitProcess(30);
    return .{ .handle = info.hProcess.?, .id = info.dwProcessId };
}
