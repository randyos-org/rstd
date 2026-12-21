//! Tests: metadesk's tree.

const std = @import("std");
const md = @import("../__root__.zig");

const testing = std.testing;
const Node = md.Node;

/// The tree as `name(child child ...)`, with tags as `@tag`.
fn shape(arena: std.mem.Allocator, node: *const Node) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var tag = node.first_tag;
    while (tag) |t| : (tag = t.next) try out.print(arena, "@{s} ", .{t.string});
    try out.appendSlice(arena, node.string);
    if (node.first != null) {
        try out.append(arena, '(');
        var it = node.first;
        while (it) |c| : (it = c.next) {
            try out.appendSlice(arena, try shape(arena, c));
            if (c.next != null) try out.append(arena, ' ');
        }
        try out.append(arena, ')');
    }
    return out.items;
}

fn expectShape(text: []const u8, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const r = try md.parseText(arena.allocator(), "f", text);
    try testing.expectEqual(@as(usize, 0), r.msgs.len);
    try testing.expectEqualStrings(expected, try shape(arena.allocator(), r.root));
}

test "metadesk tree: children in braces and to the line's end" {
    try expectShape("a: b c\nd", "f(a(b c) d)");
    try expectShape("a: { b, c; d }", "f(a(b c d))");
    try expectShape("a:\n{\n  b: x y\n  c\n}\ne", "f(a(b(x y) c) e)");
    try expectShape("a: b: c\nd", "f(a(b(c)) d)");
    try expectShape("a: (1, 2) [3]", "f(a(1 2) (3))");
    try expectShape("{x} \"s t\": 'u'", "f((x) s t(u))");
}

test "metadesk tree: tags, separators and delimiters as flags" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const r = try md.parseText(arena.allocator(), "f", "@t(1) @u a: {b, c}");
    try testing.expectEqual(@as(usize, 0), r.msgs.len);
    try testing.expectEqualStrings("f(@t @u a(b c))", try shape(arena.allocator(), r.root));
    const a = r.root.childFromString("a") orelse return error.TestUnexpectedResult;
    try testing.expect(a.flags & Node.flag.has_brace_left != 0 and a.flags & Node.flag.has_brace_right != 0);
    const t = a.tagFromString("t") orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("1", (t.first orelse return error.TestUnexpectedResult).string);
    const b = a.childFromString("b") orelse return error.TestUnexpectedResult;
    try testing.expect(b.flags & Node.flag.is_before_comma != 0);
    try testing.expect(b.flags & Node.flag.identifier != 0);
}

test "metadesk tree: errors are messages" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const r = try md.parseText(arena.allocator(), "f", "a # b\nc:\n\n\nd @");
    try testing.expectEqual(@as(usize, 3), r.msgs.len);
    try testing.expectEqualStrings("Unexpected reserved symbol \"#\".", r.msgs[0].string);
    try testing.expectEqual(md.Msg.Kind.warning, r.msgs[1].kind);
    try testing.expectEqualStrings("Tag label expected after @ symbol.", r.msgs[2].string);
    try testing.expectEqualStrings("f(a b c d)", try shape(arena.allocator(), r.root));
}
