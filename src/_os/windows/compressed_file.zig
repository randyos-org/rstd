//! A file compressed by itself, as `compress.exe` and `makecab.exe` write
//! one and a symbol store keeps one (`NAME.pd_`): a cabinet (MSZIP or LZX)
//! of the one file, or the older LZ format. Windows's own setup library
//! reads it.
const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const setupapi = win32.setupapi;

/// `NotCompressed`: the file is none of these.
pub const Error = error{ InvalidUtf8, OutOfMemory, NotCompressed, Failed };

/// Writes the file in `source` to `target`, over one there. Paths are
/// UTF-8. What is written of a damaged file stays.
pub fn expand(gpa: Allocator, source: []const u8, target: []const u8) Error!void {
    const from = try std.unicode.utf8ToUtf16LeAllocZ(gpa, source);
    defer gpa.free(from);
    const to = try std.unicode.utf8ToUtf16LeAllocZ(gpa, target);
    defer gpa.free(to);
    // the call copies what is not compressed, and has no path with `/`
    std.mem.replaceScalar(u16, from, '/', '\\');
    std.mem.replaceScalar(u16, to, '/', '\\');
    var name: ?[*:0]u16 = null;
    var packed_size: u32 = 0;
    var size: u32 = 0;
    var kind: u32 = 0;
    const got = setupapi.SetupGetFileCompressionInfoW(from, &name, &packed_size, &size, &kind);
    if (name) |n| _ = win32.kernel32.LocalFree(@bitCast(@intFromPtr(n)));
    if (got != 0) return error.Failed;
    if (kind == 0) return error.NotCompressed;
    if (setupapi.SetupDecompressOrCopyFileW(from, to, &kind) != 0) return error.Failed;
}

test {
    _ = @import("_test/compressed_file.zig");
}
