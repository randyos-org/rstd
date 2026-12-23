//! An emoji of several characters as glyphs: one where a font has a
//! ligature for all of it, the text's own first, then the fallback's, one
//! in colors before one that is not (the reverse where the text asks);
//! else the fewest glyphs either gives. Kept per style, as single glyphs are.

const std = @import("std");
const emoji = @import("../shape/emoji.zig");
const utf8 = @import("../shape/utf8.zig");
const GlyphCache = @import("../render/GlyphCache.zig");
const color = @import("../render/color/__root__.zig");
const Sfnt = @import("../sfnt/Sfnt.zig");
const GlyphIndex = @import("../sfnt/types.zig").GlyphIndex;
const GsubTable = @import("../sfnt/tables/gsub/GsubTable.zig");
const Cache = @import("Cache.zig");
const Face = @import("Face.zig");
const Style = @import("Style.zig");

/// The features an emoji's ligatures are under.
const features = [_][4]u8{ "ccmp".*, "rlig".*, "liga".* };

/// A glyph, and the bytes of the sequence it stands for.
pub const Part = struct { glyph: GlyphCache.Glyph, len: u16 };

/// The glyphs `text`, a sequence of `emoji`'s, is drawn with, valid until
/// the cache's next `reset`; their lengths add up to its.
pub fn partsOf(self: *Cache, style: *Style, face: *Face, text: []const u8, presentation: emoji.Presentation) Cache.Error![]const Part {
    if (style.sequences.get(text)) |parts| return parts;
    var codepoints: [emoji.max_codepoints]Codepoint = undefined;
    const cps = decodeAll(text, &codepoints);

    var buffers: [2][emoji.max_codepoints]GsubTable.Item = undefined;
    var spare: u1 = 0;
    var best: ?Choice = null;
    var fonts = self.fontsFor(face, cps[0].value);
    while (try fonts.next()) |font| {
        const items = glyphsOf(&font.face.sfnt, cps, &buffers[spare]) orelse continue;
        const choice: Choice = .{ .font = font, .items = items, .asked = color.has(&font.face.sfnt, items[0].glyph) == (presentation == .emoji) };
        if (best) |b| if (!choice.betterThan(b)) continue;
        best = choice;
        spare = 1 - spare;
        if (choice.asked and items.len == 1) break;
    }

    var parts: std.ArrayList(Part) = .empty;
    defer parts.deinit(self.gpa);
    if (best) |b| {
        try parts.ensureTotalCapacity(self.gpa, b.items.len);
        for (b.items) |item| parts.appendAssumeCapacity(.{ .glyph = try self.rasterize(style, b.font, item.glyph, b.items.len), .len = item.len });
    } else for (cps) |cp| {
        // no font has all of it: each character by itself
        if (parts.items.len > 0 and emoji.isInvisible(cp.value)) {
            parts.items[parts.items.len - 1].len += cp.len;
        } else try parts.append(self.gpa, .{ .glyph = try self.glyphOf(style, face, cp.value), .len = cp.len });
    }

    try style.sequences.ensureUnusedCapacity(self.gpa, 1);
    const key = try self.gpa.dupe(u8, text);
    errdefer self.gpa.free(key);
    const kept = try parts.toOwnedSlice(self.gpa);
    style.sequences.putAssumeCapacityNoClobber(key, kept);
    return kept;
}

const Choice = struct {
    font: Cache.Source,
    items: []const GsubTable.Item,
    /// Drawn in colors or not, as the presentation asks.
    asked: bool,

    fn betterThan(a: Choice, b: Choice) bool {
        if (a.asked != b.asked) return a.asked;
        return a.items.len < b.items.len;
    }
};

const Codepoint = struct { value: u21, len: u16 };

fn decodeAll(text: []const u8, out: *[emoji.max_codepoints]Codepoint) []const Codepoint {
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (n += 1) {
        const d = utf8.decode(text[i..]);
        out[n] = .{ .value = d.codepoint orelse std.unicode.replacement_character, .len = d.size };
        i += d.size;
    }
    return out[0..n];
}

/// `cps` in the font's glyphs after its ligatures, a character that draws
/// nothing counted with the glyph before it; null when the font lacks one
/// that does draw.
fn glyphsOf(sfnt: *const Sfnt, cps: []const Codepoint, out: *[emoji.max_codepoints]GsubTable.Item) ?[]const GsubTable.Item {
    var n: usize = 0;
    for (cps) |cp| {
        const glyph = if (emoji.isSelector(cp.value)) null else sfnt.getGlyphIndex(cp.value);
        if (glyph) |g| {
            out[n] = .{ .glyph = g, .len = cp.len };
            n += 1;
        } else {
            if (n == 0 or !emoji.isInvisible(cp.value)) return null;
            out[n - 1].len += cp.len;
        }
    }
    const items = if (sfnt.gsub) |gsub| gsub.ligate(&features, out[0..n]) else out[0..n];
    // a joiner no ligature took has a glyph of its own, usually blank
    n = 0;
    for (items) |item| {
        if (n > 0 and isInvisibleGlyph(sfnt, cps, item.glyph)) {
            out[n - 1].len += item.len;
        } else {
            out[n] = item;
            n += 1;
        }
    }
    return out[0..n];
}

fn isInvisibleGlyph(sfnt: *const Sfnt, cps: []const Codepoint, glyph: GlyphIndex) bool {
    for (cps) |cp| {
        if (emoji.isInvisible(cp.value) and sfnt.getGlyphIndex(cp.value) == glyph) return true;
    }
    return false;
}
