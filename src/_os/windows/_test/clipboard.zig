const std = @import("std");
const rstd = @import("rstd");
const clipboard = rstd.windows.clipboard;

const L = std.unicode.utf8ToUtf16LeStringLiteral;
const gpa = std.testing.allocator;

// the clipboard itself is the user's; these tests stay off it

test "clipboard text: line ends become CRLF in UTF-16, and back" {
    const wide = try clipboard.toWindows(gpa, "one\ntwo\r\nthree\n");
    defer gpa.free(wide);
    try std.testing.expectEqualSlices(u16, L("one\r\ntwo\r\nthree\r\n"), wide);
    const back = try clipboard.fromWindows(gpa, wide);
    defer gpa.free(back);
    try std.testing.expectEqualStrings("one\ntwo\nthree\n", back);
}

test "clipboard text: beyond ASCII, a lone CR, and nothing" {
    const wide = try clipboard.toWindows(gpa, "Größe\r€\n");
    defer gpa.free(wide);
    try std.testing.expectEqualSlices(u16, L("Größe\r€\r\n"), wide);
    const back = try clipboard.fromWindows(gpa, wide);
    defer gpa.free(back);
    try std.testing.expectEqualStrings("Größe\r€\n", back);
    const empty = try clipboard.toWindows(gpa, "");
    defer gpa.free(empty);
    try std.testing.expectEqual(0, empty.len);
}

test "clipboard text: bad text is an error" {
    try std.testing.expectError(error.InvalidUtf8, clipboard.toWindows(gpa, "\xff"));
    try std.testing.expectError(error.InvalidUtf16, clipboard.fromWindows(gpa, &.{0xd800}));
}
