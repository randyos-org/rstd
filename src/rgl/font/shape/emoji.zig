//! Emoji of more than one character (Unicode Technical Standard 51): a flag
//! of two regional indicators, a character with a variation selector, a
//! skin tone, a keycap or tags, and such elements joined by zero-width
//! joiners. An emoji font has one glyph for each such sequence it knows.

const rstd = @import("rstd");
const utf8 = rstd.rgl.font.shape.utf8;

/// How a character is asked to be drawn.
pub const Presentation = enum { text, emoji };

/// An emoji at the start of a string.
pub const Sequence = struct {
    /// In bytes.
    len: usize,
    presentation: Presentation,
};

const text_selector = 0xFE0E;
const emoji_selector = 0xFE0F;
const joiner = 0x200D;
const keycap = 0x20E3;

/// The most characters taken as one; Unicode's longest has ten.
pub const max_codepoints = 32;

/// The emoji of more than one character that `s` begins with; null for a
/// character alone.
pub fn sequence(s: []const u8) ?Sequence {
    if (s.len == 0) return null;
    const first = utf8.decode(s);
    const cp = first.codepoint orelse return null;
    if (isRegional(cp)) {
        const second = next(s, first.size) orelse return null;
        if (!isRegional(second.codepoint)) return null;
        return .{ .len = second.end, .presentation = .emoji };
    }
    var e = element(s, 0) orelse return null;
    while (e.count < max_codepoints) {
        const join = next(s, e.end) orelse break;
        if (join.codepoint != joiner) break;
        const more = element(s, join.end) orelse break;
        if (isDigit(more.base) or e.count + 1 + more.count > max_codepoints) break;
        e = .{ .base = e.base, .end = more.end, .count = e.count + 1 + more.count, .presentation = .emoji };
    }
    if (e.count < 2) return null;
    return .{ .len = e.end, .presentation = e.presentation };
}

/// Whether a character draws nothing by itself: a font without a glyph for
/// it is not missing one.
pub fn isInvisible(cp: u21) bool {
    return switch (cp) {
        joiner, text_selector, emoji_selector, 0xE0020...0xE007F => true,
        else => false,
    };
}

/// Whether `cp` only chooses how the character before it is drawn; a font's
/// ligatures leave it out.
pub fn isSelector(cp: u21) bool {
    return cp == text_selector or cp == emoji_selector;
}

/// Whether `cp`, with no selector after it, is drawn as an emoji rather than
/// as text: `Emoji_Presentation` of Unicode's `emoji-data.txt` below
/// U+1F000, and every character of the planes' pictographs from there up.
pub fn isEmojiByDefault(cp: u21) bool {
    return switch (cp) {
        // zig fmt: off
        0x231A...0x231B, 0x23E9...0x23EC, 0x23F0, 0x23F3, 0x25FD...0x25FE, 0x2614...0x2615, 0x2648...0x2653,
        0x267F, 0x2693, 0x26A1, 0x26AA...0x26AB, 0x26BD...0x26BE, 0x26C4...0x26C5, 0x26CE, 0x26D4, 0x26EA,
        0x26F2...0x26F3, 0x26F5, 0x26FA, 0x26FD, 0x2705, 0x270A...0x270B, 0x2728, 0x274C, 0x274E,
        0x2753...0x2755, 0x2757, 0x2795...0x2797, 0x27B0, 0x27BF, 0x2B1B...0x2B1C, 0x2B50, 0x2B55,
        0x1F000...0x1FBFF,
        => true,
        // zig fmt: on
        else => false,
    };
}

const Element = struct { base: u21, end: usize, count: usize, presentation: Presentation };

/// One character at `at` and what follows it as part of it.
fn element(s: []const u8, at: usize) ?Element {
    const base = next(s, at) orelse return null;
    const digit = isDigit(base.codepoint);
    if (!digit and !mayBeEmoji(base.codepoint)) return null;
    var e: Element = .{ .base = base.codepoint, .end = base.end, .count = 1, .presentation = .text };
    while (e.count < max_codepoints) {
        const c = next(s, e.end) orelse break;
        switch (c.codepoint) {
            text_selector => {},
            emoji_selector => if (!digit) {
                e.presentation = .emoji;
            },
            keycap => e.presentation = .emoji,
            0x1F3FB...0x1F3FF, 0xE0020...0xE007F => {
                if (digit) break;
                e.presentation = .emoji;
            },
            else => break,
        }
        e.end = c.end;
        e.count += 1;
    }
    return e;
}

const Next = struct { codepoint: u21, end: usize };

fn next(s: []const u8, at: usize) ?Next {
    if (at >= s.len) return null;
    const d = utf8.decode(s[at..]);
    return .{ .codepoint = d.codepoint orelse return null, .end = at + d.size };
}

fn isRegional(cp: u21) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

/// The characters keycaps are made of.
fn isDigit(cp: u21) bool {
    return cp == '#' or cp == '*' or (cp >= '0' and cp <= '9');
}

/// A bound, not Unicode's list: whether a font has the glyph decides. It
/// leaves out the scripts that join their letters with the same joiner.
fn mayBeEmoji(cp: u21) bool {
    if (cp == 0xA9 or cp == 0xAE) return true;
    return cp >= 0x203C and cp != keycap and !isInvisible(cp) and !isRegional(cp);
}

test {
    _ = @import("_test/emoji.zig");
}
