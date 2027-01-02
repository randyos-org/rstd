const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const fonts = rstd.windows.fonts;

const testing = std.testing;

test "fonts: a file's name is found in the Windows fonts folder" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const path = try fonts.find(testing.allocator, "consola.ttf") orelse return error.TestUnexpectedResult;
    defer testing.allocator.free(path);
    try testing.expect(std.ascii.endsWithIgnoreCase(path, "\\Fonts\\consola.ttf"));
}

test "fonts: a family is found by its name, case ignored" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const path = try fonts.find(testing.allocator, "consolas") orelse return error.TestUnexpectedResult;
    defer testing.allocator.free(path);
    try testing.expect(std.ascii.endsWithIgnoreCase(path, "\\consola.ttf"));
}

test "fonts: a missing font, and a path, are not found" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    try testing.expect(try fonts.find(testing.allocator, "No Such Font Family") == null);
    try testing.expect(try fonts.find(testing.allocator, "C:\\Windows\\Fonts\\consola.ttf") == null);
    try testing.expect(try fonts.find(testing.allocator, "") == null);
}

test "fonts: the registry's names of families" {
    try testing.expect(fonts.namesFamily("Consolas (TrueType)", "Consolas"));
    try testing.expect(fonts.namesFamily("Cambria & Cambria Math (TrueType)", "cambria math"));
    try testing.expect(fonts.namesFamily("Cascadia Code Regular (TrueType)", "Cascadia Code"));
    try testing.expect(!fonts.namesFamily("Consolas Bold (TrueType)", "Consolas"));
    try testing.expect(!fonts.namesFamily("Segoe UI (TrueType)", "Segoe"));
}
