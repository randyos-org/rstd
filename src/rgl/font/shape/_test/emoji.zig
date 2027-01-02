//! Tests: which characters make one emoji.

const std = @import("std");
const rstd = @import("rstd");
const emoji = rstd.rgl.font.shape.emoji;

const testing = std.testing;

fn expectSequence(s: []const u8, len: usize, presentation: emoji.Presentation) !void {
    const got = emoji.sequence(s) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(len, got.len);
    try testing.expectEqual(presentation, got.presentation);
}

test "emoji: sequences of selectors, tones, keycaps, flags, tags and joiners" {
    // two flags in a row are two; a third indicator starts another
    try expectSequence("\u{1F1EF}\u{1F1F5}\u{1F1FA}\u{1F1F8}", 8, .emoji);
    try expectSequence("\u{2764}\u{FE0F}!", 6, .emoji);
    try expectSequence("\u{2764}\u{FE0E}", 6, .text);
    try expectSequence("\u{A9}\u{FE0F}", 5, .emoji);
    try expectSequence("\u{1F44D}\u{1F3FD}\u{1F44D}", 8, .emoji);
    try expectSequence("1\u{FE0F}\u{20E3}2", 7, .emoji);
    try expectSequence("#\u{20E3}", 4, .emoji);
    // a digit is no emoji by itself
    try expectSequence("1\u{FE0F}2", 4, .text);
    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}";
    try expectSequence(family ++ "\u{1F468}", family.len, .emoji);
    try expectSequence("\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}", 14, .emoji);
    try expectSequence("\u{1F3F4}\u{E0067}\u{E0062}\u{E007F}a", 16, .emoji);
    // a joiner with nothing to join stays out
    try expectSequence("\u{1F44D}\u{1F3FD}\u{200D}a", 8, .emoji);
}

test "emoji: a character alone, letters and wrong bytes are none" {
    for ([_][]const u8{ "", "a", "1", "12", "\u{1F600}", "\u{1F600}\u{1F600}", "\u{1F1EF}", "\u{1F1EF}a", "\u{4E00}\u{4E8C}", "\u{0915}\u{094D}\u{200D}\u{0937}", "\u{1F600}\u{200D}", "\xf0\x9f", "\u{1F600}\xef\xb8", "\u{200D}\u{1F600}", "a\u{FE0F}" }) |s| {
        try testing.expectEqual(null, emoji.sequence(s));
    }
}

test "emoji: a sequence without end is cut at a bound" {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(testing.allocator);
    for (0..100) |_| try s.appendSlice(testing.allocator, "\u{1F468}\u{200D}");
    const got = emoji.sequence(s.items) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(16 * 4 + 15 * 3, got.len);
    s.clearRetainingCapacity();
    for (0..100) |_| try s.appendSlice(testing.allocator, "\u{1F3FD}");
    try testing.expectEqual(32 * 4, (emoji.sequence(s.items) orelse return error.TestUnexpectedResult).len);
}

test "emoji: drawn as text or as an emoji without a selector" {
    for ([_]u21{ 0x1F600, 0x1F1E6, 0x2705, 0x2B50, 0x231A }) |cp| try testing.expect(emoji.isEmojiByDefault(cp));
    for ([_]u21{ '1', 0xA9, 0x2714, 0x2764, 0x26A0, 0x4E00, 0x20000 }) |cp| try testing.expect(!emoji.isEmojiByDefault(cp));
}
