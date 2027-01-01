//! What the shell does with a file: moving it to the recycle bin, opening
//! it with the program Windows has for its kind, and showing it selected
//! in Explorer. Paths are UTF-8 and absolute.
const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const shell = win32.ui.shell;
const shell32 = win32.shell32;

pub const Error = error{ InvalidUtf8, OutOfMemory, Failed };

/// Moves the file or folder `path` to the recycle bin, without asking;
/// Windows asks before deleting it for good where it cannot be recycled
/// (`FOF_WANTNUKEWARNING`).
pub fn recycle(gpa: Allocator, path: []const u8) Error!void {
    // a list of paths, each ending in a zero, and the list in another
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(gpa, path);
    defer gpa.free(wide);
    const from = try gpa.alloc(u16, wide.len + 2);
    defer gpa.free(from);
    @memcpy(from[0..wide.len], wide);
    from[wide.len] = 0;
    from[wide.len + 1] = 0;
    const flags = shell.FOF_ALLOWUNDO | shell.FOF_NOCONFIRMATION | shell.FOF_SILENT | shell.FOF_NOERRORUI | shell.FOF_WANTNUKEWARNING;
    var op: shell.SHFILEOPSTRUCTW = .{
        .hwnd = null,
        .wFunc = shell.FO_DELETE,
        .pFrom = from.ptr,
        .pTo = null,
        .fFlags = @intCast(flags),
        .fAnyOperationsAborted = 0,
        .hNameMappings = null,
        .lpszProgressTitle = null,
    };
    if (shell32.SHFileOperationW(&op) != 0 or op.fAnyOperationsAborted != 0) return error.Failed;
}

/// Opens `path` with the program Windows associates with its kind.
pub fn openWithDefault(gpa: Allocator, path: []const u8) Error!void {
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(gpa, path);
    defer gpa.free(wide);
    try execute(std.unicode.utf8ToUtf16LeStringLiteral("open"), wide, null);
}

/// Opens an Explorer window on the folder of `path`, with it selected.
pub fn showInExplorer(gpa: Allocator, path: []const u8) Error!void {
    const args = try std.mem.concat(gpa, u8, &.{ "/select,\"", path, "\"" });
    defer gpa.free(args);
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(gpa, args);
    defer gpa.free(wide);
    try execute(std.unicode.utf8ToUtf16LeStringLiteral("open"), std.unicode.utf8ToUtf16LeStringLiteral("explorer.exe"), wide);
}

fn execute(verb: [*:0]const u16, file: [*:0]const u16, params: ?[*:0]const u16) Error!void {
    const r = shell32.ShellExecuteW(null, verb, file, params, null, win32.ui.windows_and_messaging.SW_SHOWNORMAL);
    // a number above 32 for success, as the function's documentation says
    if (@intFromPtr(r) <= 32) return error.Failed;
}
