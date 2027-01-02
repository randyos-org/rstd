const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const format = text.format;

/// A buffer of the file `bytes` (copied), and its text.
fn load(bytes: []const u8) !Buffer {
    return Buffer.initFile(testing.allocator, try testing.allocator.dupe(u8, bytes));
}

fn written(b: *const Buffer) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try b.write(&out.writer);
    return out.toOwnedSlice();
}

fn expectRoundTrip(bytes: []const u8, encoding: format.Encoding, ending: format.LineEnding, utf8: []const u8) !void {
    var b = try load(bytes);
    defer b.deinit();
    try testing.expectEqual(encoding, b.format.encoding);
    try testing.expectEqual(ending, b.format.line_ending);
    const t = try b.slice(testing.allocator, .{ .max = b.len() });
    defer testing.allocator.free(t);
    try testing.expectEqualStrings(utf8, t);
    const w = try written(&b);
    defer testing.allocator.free(w);
    try testing.expectEqualSlices(u8, bytes, w);
}

test "text: files keep their encoding and line endings" {
    try expectRoundTrip("a\nb\n", .utf8, .lf, "a\nb\n");
    try expectRoundTrip("a\r\nb\r\nc\n", .utf8, .crlf, "a\r\nb\r\nc\n");
    try expectRoundTrip("\xef\xbb\xbfh\xc3\xa9\r\n", .utf8_bom, .crlf, "h\xc3\xa9\r\n");
    try expectRoundTrip("\xff\xfeh\x00\xe9\x00\n\x00\x3d\xd8\x00\xde", .utf16le, .lf, "h\xc3\xa9\n\xf0\x9f\x98\x80");
    try expectRoundTrip("\xfe\xff\x00h\x00\r\x00\n", .utf16be, .crlf, "h\r\n");
    // bytes that are not UTF-8 are kept as they are
    try expectRoundTrip("\xff\x80x", .utf8, .lf, "\xff\x80x");
    try expectRoundTrip("", .utf8, .lf, "");
}

test "text: bad UTF-16" {
    try testing.expectError(error.InvalidUtf16, load("\xff\xfeh"));
    try testing.expectError(error.InvalidUtf16, load("\xff\xfe\x00\xd8"));
}

test "text: an edited UTF-16 file" {
    var b = try load("\xff\xfea\x00b\x00");
    defer b.deinit();
    // a character cut between pieces is written whole
    try b.replace(.{ .min = 1, .max = 1 }, "\xe2\x82");
    try b.replace(.{ .min = 3, .max = 3 }, "\xac");
    const w = try written(&b);
    defer testing.allocator.free(w);
    try testing.expectEqualSlices(u8, "\xff\xfea\x00\xac\x20b\x00", w);
    try b.replace(.{ .min = 0, .max = 0 }, "\xff");
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try testing.expectError(error.InvalidUtf8, b.write(&out.writer));
}

test "text: line endings of pasted text" {
    const t = try format.withLineEndings(testing.allocator, "a\nb\r\nc\rd", .crlf);
    defer testing.allocator.free(t);
    try testing.expectEqualStrings("a\r\nb\r\nc\r\nd", t);
}
