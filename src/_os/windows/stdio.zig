//! The standard files as this process was given them. `std.Io.File.stdout`
//! and its like take every handle to be opened for synchronous use, and the
//! first read or write of one that is not ends in an `unreachable`; the
//! pipes MSYS2 and Git Bash make are overlapped ones.
const std = @import("std");
const windows = std.os.windows;

const File = std.Io.File;

/// `file` with its flags as its handle was opened.
pub fn asOpened(file: File) File {
    return .{ .handle = file.handle, .flags = .{ .nonblocking = isOverlapped(file.handle) } };
}

/// Whether `handle` was opened for overlapped use; false for what is not a
/// file.
pub fn isOverlapped(handle: windows.HANDLE) bool {
    var status: windows.IO_STATUS_BLOCK = undefined;
    var info: windows.FILE.MODE.INFORMATION = undefined;
    return switch (windows.ntdll.NtQueryInformationFile(handle, &status, &info, @sizeOf(@TypeOf(info)), .Mode)) {
        .SUCCESS => info.Mode.IO == .ASYNCHRONOUS,
        else => false,
    };
}

test {
    _ = @import("_test/stdio.zig");
}
