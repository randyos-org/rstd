const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const whitespace = text.whitespace;

fn expectText(b: *const Buffer, want: []const u8) !void {
    const got = try b.slice(testing.allocator, .{ .min = 0, .max = b.len() });
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn detect(s: []const u8) !?whitespace.Indent {
    var b = try Buffer.initText(testing.allocator, s);
    defer b.deinit();
    return whitespace.detectIndent(&b);
}

test "text: the indentation is told from the lines" {
    try testing.expectEqual(@as(?whitespace.Indent, .{ .width = 2 }), try detect("a {\n  b {\n    c\n  }\n  d\n}\n"));
    try testing.expectEqual(@as(?whitespace.Indent, .{ .width = 4 }), try detect("fn a() {\n    b;\n    if (c) {\n        d;\n    }\n}\n"));
    try testing.expectEqual(@as(?whitespace.Indent, .{ .tabs = true }), try detect("a {\n\tb\n\t\tc\n}\n"));
    // a block comment's lines tell nothing
    try testing.expectEqual(@as(?whitespace.Indent, .{ .width = 4 }), try detect("/*\n * a\n */\nb {\n    c\n}\n"));
    try testing.expectEqual(@as(?whitespace.Indent, null), try detect("a\nb\n"));
    try testing.expectEqualStrings("  ", (whitespace.Indent{ .width = 2 }).unit());
    try testing.expectEqualStrings("\t", (whitespace.Indent{ .tabs = true }).unit());
}

test "text: trailing spaces and tabs come out in one step" {
    var b = try Buffer.initText(testing.allocator, "a  \nb\t \r\n  \nc");
    defer b.deinit();
    try b.setSelections(&.{.at(3)}, 0);
    try testing.expectEqual(@as(usize, 3), try whitespace.trimTrailing(testing.allocator, &b));
    try expectText(&b, "a\nb\r\n\nc");
    try testing.expectEqual(@as(u64, 1), b.primarySelection().cursor);
    try testing.expectEqual(@as(usize, 0), try whitespace.trimTrailing(testing.allocator, &b));
    try testing.expect(try b.undo());
    try expectText(&b, "a  \nb\t \r\n  \nc");
}

test "text: line endings converted, one step" {
    var b = try Buffer.initText(testing.allocator, "a\r\nb\nc");
    defer b.deinit();
    try testing.expect(try whitespace.convertLineEndings(testing.allocator, &b, .crlf));
    try expectText(&b, "a\r\nb\r\nc");
    try testing.expectEqual(text.format.LineEnding.crlf, b.format.line_ending);
    try testing.expect(!try whitespace.convertLineEndings(testing.allocator, &b, .crlf));
    try testing.expect(try whitespace.convertLineEndings(testing.allocator, &b, .lf));
    try expectText(&b, "a\nb\nc");
    try testing.expect(try b.undo());
    try expectText(&b, "a\r\nb\r\nc");
}
