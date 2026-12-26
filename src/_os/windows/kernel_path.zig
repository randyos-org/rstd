//! Paths as the kernel writes them, of drivers and of itself, for a program:
//! `\SystemRoot\system32\ntoskrnl.exe` and `\??\C:\folder\driver.sys`.

const std = @import("std");
const win32 = @import("win32");
const bytes = @import("../../bytes.zig");

const Allocator = std.mem.Allocator;

/// `path` as a program of this machine opens it, in `arena`; as it is where
/// it is neither of the two.
pub fn toProgram(arena: Allocator, path: []const u8) Allocator.Error![]const u8 {
    const drive = "\\??\\";
    const root = "\\SystemRoot\\";
    if (std.mem.startsWith(u8, path, drive)) return path[drive.len..];
    if (std.ascii.startsWithIgnoreCase(path, root)) return arena.print("{s}\\{s}", .{ try windowsFolder(arena), path[root.len..] });
    return path;
}

/// The folder Windows is in, in `arena`.
pub fn windowsFolder(arena: Allocator) Allocator.Error![]const u8 {
    var wide: [win32.foundation.MAX_PATH:0]u16 = undefined;
    const n = win32.kernel32.GetSystemWindowsDirectoryW(@ptrCast(&wide), wide.len);
    if (n == 0 or n >= wide.len) return "C:\\Windows";
    return bytes.winStrToUtf8Alloc(arena, wide[0..n]) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => "C:\\Windows",
    };
}

test "windows: the kernel's paths for a program" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("C:\\made\\up.sys", try toProgram(a, "\\??\\C:\\made\\up.sys"));
    try std.testing.expectEqualStrings("up.sys", try toProgram(a, "up.sys"));
    const ntoskrnl = try toProgram(a, "\\systemroot\\System32\\ntoskrnl.exe");
    try std.testing.expect(ntoskrnl[1] == ':' and std.mem.endsWith(u8, ntoskrnl, "\\System32\\ntoskrnl.exe"));
}
