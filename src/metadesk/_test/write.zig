//! Tests: metadesk text from a tree, and back.

const std = @import("std");
const md = @import("../__root__.zig");

const testing = std.testing;
const Node = md.Node;

const node = Node.new;

const panels_text =
    \\window: split_x panels:
    \\{
    \\  0.7:
    \\  {
    \\    a: selected
    \\    b
    \\    selected
    \\  }
    \\  0.3: c
    \\}
    \\
;

test "metadesk text: simple lists on a line, others in braces, indented" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const window = try node(a, null, "window");
    _ = try node(a, window, "split_x");
    const panels = try node(a, window, "panels");
    const left = try node(a, panels, "0.7");
    _ = try node(a, try node(a, left, "a"), "selected");
    _ = try node(a, left, "b");
    _ = try node(a, left, "selected");
    _ = try node(a, try node(a, panels, "0.3"), "c");
    const text = try md.text(testing.allocator, window);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(panels_text, text);

    // read back, the same tree
    const r = try md.parseText(a, "f", text);
    try testing.expectEqual(@as(usize, 0), r.msgs.len);
    const w = r.root.first orelse return error.TestUnexpectedResult;
    const again = try md.text(testing.allocator, w);
    defer testing.allocator.free(again);
    try testing.expectEqualStrings(panels_text, again);
}

test "metadesk text: strings that are not one label are quoted and escaped" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const root = try node(a, null, "path");
    _ = try node(a, root, "C:\\a b\n\"c\"");
    const text = try md.text(testing.allocator, root);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("path: \"C:\\\\a b\\n\\\"c\\\"\"\n", text);
    const r = try md.parseText(a, "f", text);
    const s = ((r.root.first orelse return error.TestUnexpectedResult).first orelse return error.TestUnexpectedResult).string;
    const raw = try md.escape.raw(a, s);
    try testing.expectEqualStrings("C:\\a b\n\"c\"", raw);
}

test "metadesk text: lines indented by their depth" {
    const out = try md.indented(testing.allocator, "\n\na:\n{\n  b:\n{\nc\n}\n\n}");
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("a:\n{\n  b:\n  {\n    c\n  }\n\n}\n", out);
}

test "metadesk node: a new node is its parent's last child" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const root = try Node.new(a, null, "root");
    const first = try Node.new(a, root, "a");
    const second = try Node.new(a, root, "b c");
    try testing.expectEqual(first, root.first);
    try testing.expectEqual(second, root.last);
    try testing.expectEqual(root, second.parent);
    try testing.expectEqualStrings("b c", second.raw_string);
    try testing.expectEqual(Node.Kind.main, second.kind);
}
