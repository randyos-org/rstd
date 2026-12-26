//! Tests: code actions and formatting's edits read from JSON.

const std = @import("std");
const actions = @import("../actions.zig");
const features = @import("../features.zig");

const testing = std.testing;

fn json(a: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
}

test "lsp actions: code actions and bare commands" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try actions.codeActions(a, try json(a,
        \\[{"title":"change 'x' to 'y'","kind":"quickfix","isPreferred":true,
        \\  "edit":{"changes":{"file:///a.c":[{"range":{"start":{"line":1,"character":2},"end":{"line":1,"character":3}},"newText":"y"}]}}},
        \\ {"title":"Extract","kind":"refactor.extract","disabled":{"reason":"nothing selected"},
        \\  "command":{"title":"Extract","command":"x.extract","arguments":[1]}},
        \\ {"title":"Organize","command":"x.organize","arguments":["file:///a.c"]}]
    ));
    try testing.expectEqual(3, list.len);
    try testing.expectEqualStrings("quickfix", list[0].kind);
    try testing.expect(list[0].preferred);
    try testing.expectEqual(1, list[0].edits.len);
    try testing.expectEqualStrings("y", list[0].edits[0].edits[0].new_text);
    try testing.expect(list[0].command == null);
    try testing.expectEqualStrings("nothing selected", list[1].disabled orelse "");
    try testing.expectEqualStrings("x.extract", (list[1].command orelse return error.TestExpectedCommand).command);
    try testing.expectEqualStrings("x.organize", (list[2].command orelse return error.TestExpectedCommand).command);
    try testing.expectEqual(0, list[2].edits.len);
    try testing.expectEqual(0, (try actions.codeActions(a, .null)).len);
    try testing.expectError(error.BadParams, actions.codeActions(a, try json(a, "[{\"kind\":\"quickfix\"}]")));
}

test "lsp actions: formatting's edits" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const edits = try features.textEdits(a, try json(a,
        \\[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":4}},"newText":""},
        \\ {"range":{"start":{"line":2,"character":1},"end":{"line":2,"character":1}},"newText":"  "}]
    ));
    try testing.expectEqual(2, edits.len);
    try testing.expectEqual(4, edits[0].range.end.character);
    try testing.expectEqualStrings("  ", edits[1].new_text);
    try testing.expectEqual(0, (try features.textEdits(a, .null)).len);
}
