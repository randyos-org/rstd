//! Tests: locations, symbols and workspace edits read from JSON.

const std = @import("std");
const navigation = @import("../navigation.zig");

const testing = std.testing;

fn json(a: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
}

test "lsp navigation: locations of each shape" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try navigation.locations(a, try json(a,
        \\{"uri":"file:///a.zig","range":{"start":{"line":1,"character":2},"end":{"line":1,"character":5}}}
    ));
    try testing.expectEqual(1, one.len);
    try testing.expectEqualStrings("file:///a.zig", one[0].uri);
    try testing.expectEqual(2, one[0].range.start.character);
    const links = try navigation.locations(a, try json(a,
        \\[{"targetUri":"file:///b.c","targetRange":{"start":{"line":0,"character":0},"end":{"line":9,"character":1}},
        \\  "targetSelectionRange":{"start":{"line":3,"character":4},"end":{"line":3,"character":8}}},
        \\ {"uri":"file:///c.c","range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}}}]
    ));
    try testing.expectEqual(2, links.len);
    try testing.expectEqual(3, links[0].range.start.line);
    try testing.expectEqualStrings("file:///c.c", links[1].uri);
    try testing.expectEqual(0, (try navigation.locations(a, .null)).len);
    try testing.expectError(error.BadParams, navigation.locations(a, try json(a, "[1]")));
}

test "lsp navigation: a document's symbols flattened, and a workspace's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree = try navigation.symbols(a, try json(a,
        \\[{"name":"Point","kind":23,"range":{"start":{"line":0,"character":0},"end":{"line":3,"character":1}},
        \\  "selectionRange":{"start":{"line":0,"character":6},"end":{"line":0,"character":11}},
        \\  "children":[{"name":"x","detail":"f32","kind":8,"range":{"start":{"line":1,"character":4},"end":{"line":1,"character":10}},
        \\    "selectionRange":{"start":{"line":1,"character":4},"end":{"line":1,"character":5}}}]},
        \\ {"name":"main","kind":12,"range":{"start":{"line":5,"character":0},"end":{"line":7,"character":1}},
        \\  "selectionRange":{"start":{"line":5,"character":7},"end":{"line":5,"character":11}}}]
    ));
    try testing.expectEqual(3, tree.len);
    try testing.expectEqualStrings("x", tree[1].name);
    try testing.expectEqual(1, tree[1].depth);
    try testing.expectEqualStrings("f32", tree[1].detail);
    try testing.expectEqual(navigation.SymbolKind.function, tree[2].kind orelse return error.TestExpectedKind);
    try testing.expectEqual(7, tree[2].range.start.character);
    const flat = try navigation.symbols(a, try json(a,
        \\[{"name":"helper","kind":12,"containerName":"util","location":{"uri":"file:///u.zig","range":{"start":{"line":4,"character":0},"end":{"line":4,"character":6}}}},
        \\ {"name":"Later","kind":99,"location":{"uri":"file:///l.zig"}}]
    ));
    try testing.expectEqual(2, flat.len);
    try testing.expectEqualStrings("file:///u.zig", flat[0].uri);
    try testing.expectEqualStrings("util", flat[0].container);
    try testing.expectEqual(4, flat[0].range.start.line);
    try testing.expectEqual(0, flat[1].range.start.line);
    try testing.expectEqual(0, (try navigation.symbols(a, .null)).len);
}

test "lsp navigation: a rename's edits by document" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const by_changes = try navigation.workspaceEdit(a, try json(a,
        \\{"changes":{"file:///a.zig":[{"range":{"start":{"line":0,"character":6},"end":{"line":0,"character":7}},"newText":"y"},
        \\                             {"range":{"start":{"line":2,"character":0},"end":{"line":2,"character":1}},"newText":"y"}]}}
    ));
    try testing.expectEqual(1, by_changes.len);
    try testing.expectEqual(2, by_changes[0].edits.len);
    try testing.expectEqualStrings("y", by_changes[0].edits[1].new_text);
    const by_documents = try navigation.workspaceEdit(a, try json(a,
        \\{"documentChanges":[{"kind":"create","uri":"file:///new.zig"},
        \\ {"textDocument":{"uri":"file:///b.zig","version":3},"edits":[{"range":{"start":{"line":1,"character":0},"end":{"line":1,"character":3}},"newText":"two"}]}],
        \\ "changes":{"file:///ignored.zig":[]}}
    ));
    try testing.expectEqual(1, by_documents.len);
    try testing.expectEqualStrings("file:///b.zig", by_documents[0].uri);
    try testing.expectEqual(0, (try navigation.workspaceEdit(a, .null)).len);
}
