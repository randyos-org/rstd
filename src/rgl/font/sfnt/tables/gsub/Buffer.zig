//! Glyphs being substituted, each with the first character it stands for
//! (its cluster), so that a ligature of several characters, or the glyphs
//! one is split into, can be told apart from the characters. The memory is
//! the caller's: a ligature shortens the slices, and a multiple
//! substitution lengthens them where the room allows.

const rstd = @import("rstd");
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;

const Buffer = @This();

glyphs: []GlyphIndex,
/// Of the same length as `glyphs`, never falling.
clusters: []u32,
/// Where `glyphs` and `clusters` can grow into.
room: struct { glyphs: []GlyphIndex, clusters: []u32 },

/// The first `n` of `glyphs` as the string, each glyph its own cluster;
/// the rest of `glyphs` and `clusters`, which are of one length, is room.
pub fn init(glyphs: []GlyphIndex, clusters: []u32, n: usize) Buffer {
    for (clusters[0..n], 0..) |*c, i| c.* = @intCast(i);
    return .{ .glyphs = glyphs[0..n], .clusters = clusters[0..n], .room = .{ .glyphs = glyphs, .clusters = clusters } };
}

/// Replaces the `n` glyphs from `i` by `glyph`, which keeps the first one's
/// cluster.
pub fn ligate(self: *Buffer, i: usize, n: usize, glyph: GlyphIndex) void {
    self.glyphs[i] = glyph;
    if (n < 2) return;
    const len = self.glyphs.len;
    @memmove(self.glyphs[i + 1 .. len - n + 1], self.glyphs[i + n .. len]);
    @memmove(self.clusters[i + 1 .. len - n + 1], self.clusters[i + n .. len]);
    self.resize(len - n + 1);
}

/// Replaces the glyph at `i` by `glyphs`, which keep its cluster; false,
/// and nothing replaced, where there is no room or `glyphs` is empty.
pub fn split(self: *Buffer, i: usize, glyphs: []const GlyphIndex) bool {
    const len = self.glyphs.len;
    if (glyphs.len == 0 or len - 1 + glyphs.len > self.room.glyphs.len) return false;
    const more = glyphs.len - 1;
    self.resize(len + more);
    @memmove(self.glyphs[i + glyphs.len ..], self.room.glyphs[i + 1 .. len]);
    @memmove(self.clusters[i + glyphs.len ..], self.room.clusters[i + 1 .. len]);
    @memcpy(self.glyphs[i..][0..glyphs.len], glyphs);
    @memset(self.clusters[i + 1 ..][0..more], self.clusters[i]);
    return true;
}

fn resize(self: *Buffer, n: usize) void {
    self.glyphs = self.room.glyphs[0..n];
    self.clusters = self.room.clusters[0..n];
}
