const std = @import("std");
const env_block = @import("../env_block.zig");

const testing = std.testing;

fn expectBlock(want: []const u8, given: []const []const u8, rest: []const []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try env_block.make(a, given, rest);
    try testing.expectEqualStrings(want, try std.unicode.utf16LeToUtf8Alloc(a, got));
}

test "demon: an environment has a variable given once, over the inherited one" {
    const inherited = [_][]const u8{ "=C:=C:\\dir", "Path=C:\\bin", "HOME=here" };
    const own = [_][]const u8{"_NO_DEBUG_HEAP=1"};
    try expectBlock("PATH=a=b c\x00NEW=\x00_NO_DEBUG_HEAP=1\x00=C:=C:\\dir\x00HOME=here\x00\x00", &.{ "PATH=a=b c", "NEW=" }, &.{ &own, &inherited });
    // of two given, the last
    try expectBlock("a=2\x00\x00", &.{ "A=1", "a=2" }, &.{});
    try expectBlock("\x00\x00", &.{""}, &.{});
}
