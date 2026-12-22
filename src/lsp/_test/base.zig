//! Tests: the base protocol's frames, written and read back whole from
//! bytes that come in pieces.

const std = @import("std");
const base = @import("../base.zig");

const testing = std.testing;

test "lsp base: frames read back whole, from pieces and several at once" {
    const gpa = testing.allocator;
    const a = try base.frame(gpa, "{\"x\":1}");
    defer gpa.free(a);
    try testing.expectEqualStrings("Content-Length: 7\r\n\r\n{\"x\":1}", a);
    const b = try base.frame(gpa, "{}");
    defer gpa.free(b);

    var r: base.Reader = .{};
    defer r.deinit(gpa);
    // a byte at a time: nothing until the whole body
    for (a[0 .. a.len - 1]) |c| {
        try r.feed(gpa, &.{c});
        try testing.expect(try r.next() == null);
    }
    try r.feed(gpa, a[a.len - 1 ..]);
    try testing.expectEqualStrings("{\"x\":1}", (try r.next()) orelse return error.TestExpectedMessage);
    try testing.expect(try r.next() == null);
    // two in one piece, with a content type, the name's case ignored
    try r.feed(gpa, "content-length: 2\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\n{}");
    try r.feed(gpa, b);
    try testing.expectEqualStrings("{}", (try r.next()) orelse return error.TestExpectedMessage);
    try testing.expectEqualStrings("{}", (try r.next()) orelse return error.TestExpectedMessage);
    try testing.expect(try r.next() == null);
}

test "lsp base: headers that cannot be read" {
    const gpa = testing.allocator;
    for ([_]struct { []const u8, base.Reader.Error }{
        .{ "Content-Type: x\r\n\r\n{}", error.MissingContentLength },
        .{ "Content-Length 2\r\n\r\n{}", error.BadHeader },
        .{ "Content-Length: two\r\n\r\n{}", error.BadHeader },
        .{ "Content-Length: 999999999999\r\n\r\n", error.MessageTooLarge },
    }) |c| {
        var r: base.Reader = .{};
        defer r.deinit(gpa);
        try r.feed(gpa, c[0]);
        try testing.expectError(c[1], r.next());
    }
}
