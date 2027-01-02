const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const search = text.search;

fn spans(a: std.mem.Allocator, hits: []const search.Hit, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (hits) |h| try out.print(a, "{d}:{s} ", .{ h.line, s[h.min..h.max] });
    return out.items;
}

test "text search: needles, words, case and patterns, line by line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = "const Foo = foo;\r\nfn food() void {}\nfoo_bar(FOO);\n";
    try testing.expectEqualStrings("0:Foo 0:foo 1:foo 2:foo 2:FOO ", try spans(a, try search.all(a, s, "foo", .{}, 100), s));
    try testing.expectEqualStrings("0:foo 1:foo 2:foo ", try spans(a, try search.all(a, s, "foo", .{ .match_case = true }, 100), s));
    try testing.expectEqualStrings("0:Foo 0:foo 2:FOO ", try spans(a, try search.all(a, s, "foo", .{ .whole_word = true }, 100), s));
    try testing.expectEqualStrings("1:food 2:foo_bar ", try spans(a, try search.all(a, s, "foo\\w+", .{ .pattern = true }, 100), s));
    try testing.expectEqualStrings("1:fn ", try spans(a, try search.all(a, s, "^fn", .{ .pattern = true }, 100), s));
    try testing.expectEqualStrings("0:Foo ", try spans(a, try search.all(a, s, "foo", .{}, 1), s));
    // the line's own bytes
    const h = (try search.all(a, s, "void", .{}, 100))[0];
    try testing.expectEqualStrings("fn food() void {}", s[h.line_min..h.line_max]);
    try testing.expectEqual(@as(usize, 0), (try search.all(a, s, "", .{}, 100)).len);
    try testing.expectError(error.BadPattern, search.all(a, s, "(a", .{ .pattern = true }, 100));
}
