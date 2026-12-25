//! Windows's UTF-16 text and rstd's UTF-8.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{
    /// Text given to the engine is not UTF-8.
    BadText,
};

/// `text` for a Windows call, in `a`.
pub fn from(a: Allocator, text: []const u8) Error![:0]u16 {
    return std.unicode.utf8ToUtf16LeAllocZ(a, text) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.BadText,
    };
}

/// `text` as UTF-8, in `a`, an unpaired surrogate replaced.
pub fn to(a: Allocator, text: []const u16) Allocator.Error![]const u8 {
    return a.print("{f}", .{std.unicode.fmtUtf16Le(text)});
}

/// What a call wrote to `buf`: `size` characters with the null that ends
/// them, more than `buf` holds where it was cut short.
pub fn written(a: Allocator, buf: []const u16, size: u32) Allocator.Error![]const u8 {
    return to(a, buf[0..@min(size -| 1, buf.len)]);
}

/// The text in a fixed field, up to its null.
pub fn field(text: []const u16) []const u16 {
    return text[0 .. std.mem.findScalar(u16, text, 0) orelse text.len];
}

/// `path` with backslashes, in `a`.
pub fn backslashed(a: Allocator, path: []const u8) Allocator.Error![]u8 {
    const out = try a.dupe(u8, path);
    std.mem.replaceScalar(u8, out, '/', '\\');
    return out;
}
