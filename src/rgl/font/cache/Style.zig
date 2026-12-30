//! What the cache keeps for one font at one size with one set of raster
//! flags: its metrics in pixels, each codepoint's glyph as placed on the
//! cache's pages, and this frame's runs.
//!
//! After `FNT_Hash2StyleRasterCacheNode`, `FNT_RasterCacheInfo` and
//! `FNT_RunCacheNode` (`src/font_cache/font_cache.h`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const types = @import("types.zig");
const sequence = @import("sequence.zig");
const GlyphCache = @import("../render/GlyphCache.zig");
const GlyphIndex = @import("../sfnt/types.zig").GlyphIndex;

const Allocator = std.mem.Allocator;

const Style = @This();

pub const Key = struct {
    tag: types.Tag,
    /// The size's bits, as the reference hashes the size itself.
    size_bits: u32,
    flags: types.RasterFlags,
};

/// The key of bytes that are not UTF-8, which draw the missing glyph.
pub const invalid_key: u32 = std.math.maxInt(u32);

/// The key of glyph `gid`, which a font's alternates draw a character with.
pub fn alternateKey(gid: GlyphIndex) u32 {
    return 0x8000_0000 | @as(u32, @backingInt(gid));
}

em_px: f32,
metrics: types.Metrics,
flags: types.RasterFlags,
/// Codepoints, `invalid_key`, or `alternateKey`s to their glyphs
/// (`FNT_RasterCacheInfo`), with advances in whole pixels.
glyphs: std.AutoHashMapUnmanaged(u32, GlyphCache.Glyph) = .empty,
/// Emoji of several characters to their glyphs; keys and values are owned.
sequences: std.StringHashMapUnmanaged([]const sequence.Part) = .empty,
/// In the cache's frame arena, valid while `run_frame` is the cache's frame.
runs: std.StringHashMapUnmanaged(types.Run) = .empty,
run_frame: u64 = 0,

pub fn create(gpa: Allocator, em_px: f32, metrics: types.Metrics, flags: types.RasterFlags) Allocator.Error!*Style {
    const self = try gpa.create(Style);
    self.* = .{ .em_px = em_px, .metrics = metrics, .flags = flags };
    return self;
}

pub fn destroy(self: *Style, gpa: Allocator) void {
    self.glyphs.deinit(gpa);
    var it = self.sequences.iterator();
    while (it.next()) |e| {
        gpa.free(e.key_ptr.*);
        gpa.free(e.value_ptr.*);
    }
    self.sequences.deinit(gpa);
    gpa.destroy(self);
}

/// The height a visible glyph gives a run: the line's, rounded, plus one
/// pixel, as the reference's provider sizes its raster.
pub fn lineRasterHeight(self: *const Style) f32 {
    return @round(self.metrics.lineHeight()) + 1;
}
