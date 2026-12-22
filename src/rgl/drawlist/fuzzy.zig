//! Fuzzy matching: where the space-separated parts of a needle are found
//! in a string, each part once, in any order, whatever the case and the
//! direction of slashes; the ranges are what `truncatedFancyRunFuzzyMatches`
//! highlights.
//!
//! After `FuzzyMatchRangeList` and `fuzzy_match_find`
//! (`src/base/base_strings.h`, `base_strings.c`) and `str8_find_needle`
//! with `StringMatchFlag_CaseInsensitive|StringMatchFlag_SlashInsensitive`,
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools.

const std = @import("std");
const RangeU64 = @import("text.zig").RangeU64;

const Allocator = std.mem.Allocator;

/// `FuzzyMatchRangeList`
pub const Matches = struct {
    /// Where the parts found are, in the needle's order.
    ranges: []RangeU64 = &.{},
    /// How many parts the needle has; all are found when `ranges` has as
    /// many.
    needle_part_count: u64 = 0,
    /// The bytes the ranges cover.
    total_dim: u64 = 0,

    /// Whether every part of the needle was found.
    pub fn all(self: Matches) bool {
        return self.ranges.len == self.needle_part_count;
    }
};

/// Where `needle`'s parts are in `haystack` (`fuzzy_match_find`): each the
/// first place from the start not inside a part found before.
pub fn find(arena: Allocator, needle: []const u8, haystack: []const u8) Allocator.Error!Matches {
    var ranges: std.ArrayList(RangeU64) = .empty;
    var result: Matches = .{};
    var parts = std.mem.tokenizeScalar(u8, needle, ' ');
    while (parts.next()) |part| {
        result.needle_part_count += 1;
        var pos: usize = 0;
        while (pos < haystack.len) {
            pos = findNeedle(haystack, pos, part);
            const gathered = for (ranges.items) |r| {
                if (r.min <= pos and pos < r.max) break r;
            } else null;
            pos = @intCast((gathered orelse break).max);
        }
        if (pos < haystack.len) {
            const range: RangeU64 = .{ .min = pos, .max = pos + part.len };
            try ranges.append(arena, range);
            result.total_dim += range.max - range.min;
        }
    }
    result.ranges = ranges.items;
    return result;
}

/// Where `needle` is in `haystack` from `start`, case and slash
/// insensitive; `haystack.len` if nowhere (`str8_find_needle`).
fn findNeedle(haystack: []const u8, start: usize, needle: []const u8) usize {
    if (needle.len == 0 or needle.len > haystack.len) return haystack.len;
    var i = start;
    while (i + needle.len <= haystack.len) : (i += 1) {
        for (haystack[i..][0..needle.len], needle) |a, b| {
            if (fold(a) != fold(b)) break;
        } else return i;
    }
    return haystack.len;
}

fn fold(c: u8) u8 {
    return if (c == '\\') '/' else std.ascii.toLower(c);
}
