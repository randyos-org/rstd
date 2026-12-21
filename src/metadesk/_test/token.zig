//! Tests: metadesk's tokens.

const std = @import("std");
const md = @import("../__root__.zig");

const testing = std.testing;
const f = md.token_flag;

fn expectTokens(text: []const u8, expected: []const struct { []const u8, md.TokenFlags }) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const r = try md.tokenize(arena.allocator(), text);
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, r.tokens) |e, t| {
        try testing.expectEqualStrings(e[0], t.string(text));
        try testing.expectEqual(e[1], t.flags);
    }
}

test "metadesk tokens: labels, reserved symbols, whitespace and newlines" {
    try expectTokens("a_1: {0.70 -2 .5 <= \tx}\n", &.{
        .{ "a_1", f.identifier }, .{ ":", f.reserved },   .{ " ", f.whitespace },
        .{ "{", f.reserved },     .{ "0.70", f.numeric }, .{ " ", f.whitespace },
        .{ "-2", f.numeric },     .{ " ", f.whitespace }, .{ ".5", f.numeric },
        .{ " ", f.whitespace },   .{ "<=", f.symbol },    .{ " \t", f.whitespace },
        .{ "x", f.identifier },   .{ "}", f.reserved },   .{ "\n", f.newline },
    });
}

test "metadesk tokens: comments and string literals" {
    try expectTokens("// c\n/* d */'s' \"t\\\"\" ```u```", &.{
        .{ "// c", f.comment },
        .{ "\n", f.newline },
        .{ "/* d */", f.comment },
        .{ "'s'", f.string_literal | f.string_single_quote },
        .{ " ", f.whitespace },
        .{ "\"t\\\"\"", f.string_literal | f.string_double_quote },
        .{ " ", f.whitespace },
        .{ "```u```", f.string_literal | f.string_tick | f.string_triplet },
    });
    try testing.expectEqualStrings("u", md.contentString(f.string_literal | f.string_triplet, "```u```"));
    try testing.expectEqualStrings("t\\\"", md.contentString(f.string_literal, "\"t\\\"\""));
}

test "metadesk tokens: what is left open is reported" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const r = try md.tokenize(arena.allocator(), "\"open\nx /* never");
    try testing.expectEqual(@as(usize, 2), r.msgs.len);
    try testing.expectEqualStrings("Unterminated string literal.", r.msgs[0].string);
    try testing.expectEqual(@as(usize, 0), r.msgs[0].offset);
    try testing.expectEqualStrings("Unterminated comment.", r.msgs[1].string);
    try testing.expect(r.tokens[0].has(f.broken_string_literal));
}
