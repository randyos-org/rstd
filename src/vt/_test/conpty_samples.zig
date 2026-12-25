//! The samples of the pseudo console's width test (`conpty.zig`) and of the
//! program it runs (`conpty_child.zig`): text whose width hosts and
//! terminals have counted differently.

pub const Sample = struct {
    name: []const u8,
    chars: []const u21,
    /// Cells, as libghostty-vt counts them with mode 2027 on.
    width: u16,
    /// Cells, as Windows' own console host counts them (build 26300: one or
    /// two per code point); Microsoft's newer one, 1.25, counts as `width`. A test
    /// failure here means that host changed its counting: revisit these and
    /// chasingdaylight/riptide#522's note in RIPTIDE's design.
    host: u16,
};

pub const all = [_]Sample{
    .{ .name = "CJK", .chars = &.{ 0x4E2D, 0x6587 }, .width = 4, .host = 4 },
    .{ .name = "Hangul syllable", .chars = &.{0xD55C}, .width = 2, .host = 2 },
    .{ .name = "fullwidth A", .chars = &.{0xFF21}, .width = 2, .host = 2 },
    .{ .name = "emoji", .chars = &.{0x1F600}, .width = 2, .host = 2 },
    .{ .name = "heart + VS16", .chars = &.{ 0x2764, 0xFE0F }, .width = 2, .host = 2 },
    .{ .name = "smiley + VS15", .chars = &.{ 0x263A, 0xFE0E }, .width = 1, .host = 2 },
    .{ .name = "family ZWJ", .chars = &.{ 0x1F468, 0x200D, 0x1F469, 0x200D, 0x1F467 }, .width = 2, .host = 8 },
    .{ .name = "flag", .chars = &.{ 0x1F1FA, 0x1F1F8 }, .width = 2, .host = 4 },
    .{ .name = "thumbs + tone", .chars = &.{ 0x1F44D, 0x1F3FD }, .width = 2, .host = 4 },
    .{ .name = "keycap", .chars = &.{ '1', 0xFE0F, 0x20E3 }, .width = 2, .host = 3 },
    .{ .name = "e + acute", .chars = &.{ 'e', 0x0301 }, .width = 1, .host = 2 },
    .{ .name = "a + 2 marks", .chars = &.{ 'a', 0x0308, 0x0301 }, .width = 1, .host = 3 },
    .{ .name = "Hangul jamo", .chars = &.{ 0x1100, 0x1161 }, .width = 2, .host = 3 },
    .{ .name = "Devanagari", .chars = &.{ 0x0915, 0x094D, 0x0937 }, .width = 2, .host = 3 },
    .{ .name = "Thai + mark", .chars = &.{ 0x0E01, 0x0E34 }, .width = 1, .host = 2 },
    .{ .name = "zero width space", .chars = &.{ 'x', 0x200B, 'y' }, .width = 2, .host = 3 },
    .{ .name = "middle dot", .chars = &.{0x00B7}, .width = 1, .host = 1 },
    .{ .name = "box line", .chars = &.{0x2500}, .width = 1, .host = 1 },
    .{ .name = "alpha", .chars = &.{0x03B1}, .width = 1, .host = 1 },
    .{ .name = "circled 1", .chars = &.{0x2460}, .width = 1, .host = 1 },
};

/// Written after each sample; its column is what is compared.
pub const marker = '|';

/// The rows: the samples through `WriteConsoleW` from row 0, as UTF-8
/// through `WriteFile` from `all.len`, and the host's columns, one line per
/// way, from `2 * all.len`.
pub const report_row = 2 * all.len;
