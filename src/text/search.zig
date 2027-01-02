//! Every match in a text, line by line: of a needle, ASCII letters' case
//! ignored or not, as a whole word or anywhere, or of a pattern
//! (`pattern.zig`, whose `^` and `$` are then a line's ends); as a search
//! of many files and buffers finds them.

const std = @import("std");
const rstd = @import("rstd");
const pattern = rstd.text.pattern;

const Allocator = std.mem.Allocator;

pub const Options = struct {
    match_case: bool = false,
    whole_word: bool = false,
    /// The needle is a pattern.
    pattern: bool = false,
};

pub const Hit = struct {
    /// From 0.
    line: u32,
    /// The match, as bytes of the text, and its line's.
    min: usize,
    max: usize,
    line_min: usize,
    line_max: usize,
};

pub const Error = Allocator.Error || pattern.Error;

/// The matches of `needle` in `text`, in order, none empty; at most
/// `limit`. A bad pattern is an error, and an empty needle has none.
pub fn all(arena: Allocator, text: []const u8, needle: []const u8, options: Options, limit: usize) Error![]const Hit {
    var out: std.ArrayList(Hit) = .empty;
    if (needle.len == 0) return out.items;
    if (options.pattern) _ = try pattern.find(needle, "", 0, false);
    var line: u32 = 0;
    var start: usize = 0;
    while (start <= text.len and out.items.len < limit) : (line += 1) {
        const nl = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
        const end = if (nl > start and text[nl - 1] == '\r') nl - 1 else nl;
        const s = text[start..end];
        var from: usize = 0;
        while (from <= s.len and out.items.len < limit) {
            const m = (try next(s, needle, from, options)) orelse break;
            if (m[1] == m[0]) {
                from = m[0] + 1;
                continue;
            }
            if (!options.whole_word or (!isWord(s, m[0] -% 1) and !isWord(s, m[1]))) {
                try out.append(arena, .{ .line = line, .min = start + m[0], .max = start + m[1], .line_min = start, .line_max = end });
                from = m[1];
            } else from = m[0] + 1;
        }
        if (nl == text.len) break;
        start = nl + 1;
    }
    return out.items;
}

fn next(s: []const u8, needle: []const u8, from: usize, options: Options) pattern.Error!?[2]usize {
    if (options.pattern) return pattern.find(needle, s, from, !options.match_case);
    const at = (if (options.match_case) std.mem.findPos(u8, s, from, needle) else std.ascii.findIgnoreCasePos(s, from, needle)) orelse return null;
    return .{ at, at + needle.len };
}

fn isWord(s: []const u8, i: usize) bool {
    return i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '_');
}
