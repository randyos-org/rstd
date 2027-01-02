const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const FontFallback = rstd.windows.FontFallback;

const testing = std.testing;

test "font fallback: Windows names a font's file for CJK, Hangul and an emoji" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var fallback = FontFallback.open() catch return error.SkipZigTest;
    defer fallback.close();
    for ([_]u21{ 0x4E00, 0x3042, 0xD55C, 0x1F600 }) |cp| {
        const found = try fallback.find(testing.allocator, cp) orelse return error.TestUnexpectedResult;
        defer testing.allocator.free(found.path);
        try testing.expect(std.fs.path.isAbsolute(found.path));
        try testing.expect(found.scale > 0);
    }
}

test "font fallback: a surrogate has none" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var fallback = FontFallback.open() catch return error.SkipZigTest;
    defer fallback.close();
    try testing.expect(try fallback.find(testing.allocator, 0xD800) == null);
}
