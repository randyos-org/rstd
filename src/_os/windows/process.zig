//! Processes by their IDs.
const win32 = @import("win32");

const kernel32 = win32.kernel32;
const threading = win32.system.threading;

/// Whether the process `pid` runs: false where no process has that ID or
/// the one that had it has ended; true where it runs but cannot be opened
/// (another user's, a protected one).
pub fn isRunning(pid: u32) bool {
    const access: threading.PROCESS_ACCESS_RIGHTS = .{ .QUERY_LIMITED_INFORMATION = 1, .SYNCHRONIZE = 1 };
    const h = kernel32.OpenProcess(access, 0, pid) orelse return kernel32.GetLastError() == win32.foundation.ERROR_ACCESS_DENIED;
    defer _ = kernel32.CloseHandle(h);
    // signaled once it has ended
    return kernel32.WaitForSingleObject(h, 0) != win32.foundation.WAIT_OBJECT_0;
}

test {
    _ = @import("_test/process.zig");
}
