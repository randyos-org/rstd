const std = @import("std");
const rstd = @import("rstd");
const Lines = rstd.acp.Lines;

const testing = std.testing;
const gpa = testing.allocator;

test "mcp lines: messages split across reads, CRLF and empty lines" {
    var l: Lines = .{};
    defer l.deinit(gpa);
    try l.feed(gpa, "{\"a\":1}\n{\"b\"");
    try testing.expectEqualStrings("{\"a\":1}", l.next() orelse "");
    try testing.expect(l.next() == null);
    try l.feed(gpa, ":2}\r\n\n{\"c\":3}\n");
    try testing.expectEqualStrings("{\"b\":2}", l.next() orelse "");
    try testing.expectEqualStrings("{\"c\":3}", l.next() orelse "");
    try testing.expect(l.next() == null);
    const framed = try Lines.frame(gpa, "{}");
    defer gpa.free(framed);
    try testing.expectEqualStrings("{}\n", framed);
}
