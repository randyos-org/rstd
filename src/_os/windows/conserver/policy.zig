//! Which programs may read what others wrote to the screen and type for
//! them: those at the server's own integrity level or above it, whose token
//! has no restrictions. Learned from microsoft/terminal's
//! `src/server/ProcessPolicy.cpp`.
const win32 = @import("win32");
const calls = @import("calls.zig");

const advapi32 = win32.advapi32;
const kernel32 = win32.kernel32;
const security = win32.security;
const HANDLE = win32.foundation.HANDLE;

/// Whether `call` is one of what the others may not do.
pub fn guards(call: calls.Call) bool {
    return switch (call) {
        .read_cells, .read_cell_string, .get_command_history, .write_input, .add_alias => true,
        else => false,
    };
}

/// False too for a process that cannot be asked.
pub fn trusts(process_id: u32) bool {
    const process = kernel32.OpenProcess(.{ .QUERY_LIMITED_INFORMATION = 1 }, 0, process_id) orelse return false;
    defer _ = kernel32.CloseHandle(process);
    const theirs = tokenOf(process) orelse return false;
    defer _ = kernel32.CloseHandle(theirs);
    kernel32.SetLastError(.NO_ERROR);
    if (advapi32.IsTokenRestricted(theirs) != 0 or kernel32.GetLastError() != .NO_ERROR) return false;
    const ours = tokenOf(kernel32.GetCurrentProcess() orelse return false) orelse return false;
    defer _ = kernel32.CloseHandle(ours);
    return (integrity(theirs) orelse return false) >= (integrity(ours) orelse return false);
}

fn tokenOf(process: HANDLE) ?HANDLE {
    var token: ?HANDLE = null;
    return if (advapi32.OpenProcessToken(process, .{ .QUERY = 1 }, &token) != 0) token else null;
}

fn integrity(token: HANDLE) ?u32 {
    var buf: [128]u8 align(@alignOf(security.TOKEN_MANDATORY_LABEL)) = undefined;
    var n: u32 = 0;
    if (advapi32.GetTokenInformation(token, .TokenIntegrityLevel, &buf, buf.len, &n) == 0) return null;
    const label: *const security.TOKEN_MANDATORY_LABEL = @ptrCast(&buf);
    const count = advapi32.GetSidSubAuthorityCount(label.Label.Sid) orelse return null;
    if (count.* == 0) return null;
    return (advapi32.GetSidSubAuthority(label.Label.Sid, count.* - 1) orelse return null).*;
}
