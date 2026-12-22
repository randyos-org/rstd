//! Tests: semantic tokens read with a server's legend and placed as bytes.

const std = @import("std");
const tokens = @import("../tokens.zig");

const testing = std.testing;

fn json(a: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
}

test "lsp tokens: the legend, where whole documents are given" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = (try tokens.legend(a, try json(a,
        \\{"semanticTokensProvider":{"full":{"delta":true},"legend":{"tokenTypes":["type","function"],"tokenModifiers":["declaration","readonly"]}}}
    ))) orelse return error.TestExpectedLegend;
    try testing.expectEqualStrings("function", l.typeName(1));
    try testing.expectEqualStrings("", l.typeName(7));
    try testing.expect(l.has(2, "readonly"));
    try testing.expect(!l.has(2, "declaration"));
    try testing.expect(try tokens.legend(a, try json(a,
        \\{"semanticTokensProvider":{"range":true,"legend":{"tokenTypes":[],"tokenModifiers":[]}}}
    )) == null);
    try testing.expect(try tokens.legend(a, try json(a, "{}")) == null);
}

test "lsp tokens: decoded and placed as bytes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // line 0: "Ab" at 0, "cd" at 4; line 2: "ef" at 2, after a character of two UTF-16 units
    const got = try tokens.decode(a, try json(a,
        \\{"resultId":"1","data":[0,0,2,0,0, 0,4,2,1,3, 2,2,2,0,0]}
    ));
    try testing.expectEqual(3, got.len);
    try testing.expectEqual(tokens.Token{ .line = 0, .start = 4, .length = 2, .type = 1, .modifiers = 3 }, got[1]);
    try testing.expectEqual(tokens.Token{ .line = 2, .start = 2, .length = 2, .type = 0, .modifiers = 0 }, got[2]);
    const text = "Ab, cd\r\n\n\u{1F600}ef\n";
    const placed = try tokens.place(a, text, got);
    try testing.expectEqual(3, placed.len);
    try testing.expectEqualStrings("Ab", text[placed[0].min..placed[0].max]);
    try testing.expectEqualStrings("cd", text[placed[1].min..placed[1].max]);
    try testing.expectEqualStrings("ef", text[placed[2].min..placed[2].max]);
    try testing.expectEqual(0, (try tokens.decode(a, .null)).len);
    try testing.expectError(error.BadParams, tokens.decode(a, try json(a,
        \\{"data":[0,0,2,0]}
    )));
    // a token past the text is left out
    try testing.expectEqual(0, (try tokens.place(a, "x", &.{.{ .line = 3, .start = 0, .length = 1, .type = 0, .modifiers = 0 }})).len);
}
