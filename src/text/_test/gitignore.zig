const std = @import("std");
const text = @import("../__root__.zig");

const testing = std.testing;
const gitignore = text.gitignore;
const glob = gitignore.glob;

test "text gitignore: globs" {
    try testing.expect(glob("*.o", "main.o"));
    try testing.expect(!glob("*.o", "dir/main.o"));
    try testing.expect(glob("a?c", "abc"));
    try testing.expect(!glob("a?c", "a/c"));
    try testing.expect(glob("[a-c]x", "bx"));
    try testing.expect(!glob("[!a-c]x", "bx"));
    try testing.expect(glob("\\*", "*"));
    try testing.expect(!glob("\\*", "a"));
    try testing.expect(glob("[x", "[x"));
    try testing.expect(glob("**/b", "b"));
    try testing.expect(glob("**/b", "a/c/b"));
    try testing.expect(glob("a/**/b", "a/b"));
    try testing.expect(glob("a/**/b", "a/x/y/b"));
    try testing.expect(!glob("a/**/b", "x/a/b"));
    try testing.expect(glob("a/**", "a/x/y"));
    try testing.expect(glob("a**b", "axxb"));
}

test "text gitignore: a file's rules, the last that matches deciding" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ig = try gitignore.Ignore.parse(arena.allocator(),
        \\# build output
        \\zig-out/
        \\.zig-cache
        \\*.log
        \\!keep.log
        \\/top.txt
        \\docs/*.html
        \\
    ++ "trailing\\ \n");
    try testing.expectEqual(@as(?bool, true), ig.match("zig-out", true));
    try testing.expectEqual(@as(?bool, null), ig.match("zig-out", false));
    try testing.expectEqual(@as(?bool, true), ig.match("sub/.zig-cache", true));
    try testing.expectEqual(@as(?bool, true), ig.match("a/b/x.log", false));
    try testing.expectEqual(@as(?bool, false), ig.match("a/keep.log", false));
    try testing.expectEqual(@as(?bool, true), ig.match("top.txt", false));
    try testing.expectEqual(@as(?bool, null), ig.match("sub/top.txt", false));
    try testing.expectEqual(@as(?bool, true), ig.match("docs/a.html", false));
    try testing.expectEqual(@as(?bool, null), ig.match("docs/sub/a.html", false));
    try testing.expectEqual(@as(?bool, true), ig.match("trailing ", false));
    try testing.expectEqual(@as(?bool, null), ig.match("main.zig", false));
}
