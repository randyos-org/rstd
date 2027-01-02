const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const matches = text.pattern.matches;

test "text: patterns of tree-sitter queries" {
    // tree-sitter-c's constants, as a regular expression
    try testing.expect(try matches("^[A-Z][A-Z\\d_]*$", "MAX_LEN2"));
    try testing.expect(!try matches("^[A-Z][A-Z\\d_]*$", "Max"));
    try testing.expect(!try matches("^[A-Z][A-Z\\d_]*$", "_A"));
    // tree-sitter-zig's types, constants and doc comments, as Lua patterns
    try testing.expect(try matches("^[A-Z_][a-zA-Z0-9_]*", "Allocator"));
    try testing.expect(!try matches("^[A-Z_][a-zA-Z0-9_]*", "std"));
    try testing.expect(try matches("^[A-Z][A-Z_0-9]+$", "ABC_1"));
    try testing.expect(!try matches("^[A-Z][A-Z_0-9]+$", "A"));
    try testing.expect(try matches("^//!", "//! the file"));
    try testing.expect(!try matches("^//!", "/// a decl"));
}

test "text: patterns' classes, sets and repeats" {
    try testing.expect(try matches("b+c", "aabbbc"));
    try testing.expect(!try matches("^b+c", "aabbbc"));
    try testing.expect(try matches("^a?b", "b"));
    try testing.expect(try matches("^%a%w*$", "x1y"));
    try testing.expect(!try matches("^%a%w*$", "x_y"));
    try testing.expect(try matches("^\\w+$", "x_y"));
    try testing.expect(try matches("^[^0-9]+$", "abc"));
    try testing.expect(!try matches("^[^0-9]+$", "a1c"));
    try testing.expect(try matches("^%S+$", "abc"));
    try testing.expect(try matches("a.c$", "xabc"));
    try testing.expect(try matches("", "x"));
    try testing.expectError(error.BadPattern, matches("(a|b)", "a"));
    try testing.expectError(error.BadPattern, matches("[ab", "a"));
}

test "text: a pattern's matches found, case folded or not" {
    const find = text.pattern.find;
    try testing.expectEqual(@as(?[2]usize, .{ 2, 5 }), try find("b+c", "aabbc", 0, false));
    try testing.expectEqual(@as(?[2]usize, null), try find("b+c", "aaBBC", 0, false));
    try testing.expectEqual(@as(?[2]usize, .{ 2, 5 }), try find("b+c", "aaBBC", 0, true));
    try testing.expectEqual(@as(?[2]usize, .{ 4, 6 }), try find("[a-c]x", "axb bx", 1, false));
    try testing.expectEqual(@as(?[2]usize, null), try find("^a", "aa", 1, false));
}
