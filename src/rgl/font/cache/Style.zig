//! What the cache keeps for one font at one size with one set of raster
//! flags: its metrics in pixels, each codepoint's glyph as placed on the
//! cache's pages, and this frame's runs.
//!
//! After `FNT_Hash2StyleRasterCacheNode`, `FNT_RasterCacheInfo` and
//! `FNT_RunCacheNode` (`src/font_cache/font_cache.h`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const sequence = @import("sequence.zig");
const GlyphCache = rstd.rgl.font.render.GlyphCache;
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;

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

/// A glyph in `glyphs`: a codepoint, `invalid_key` or an `alternateKey`,
/// and the quarter pixel it is shifted right by.
pub const GlyphKey = struct { key: u32, phase: u8 = 0 };

/// The parts of a pixel a glyph is rasterized at without whole-pixel
/// advances. Beyond the reference, which rounds advances; quarters, as
/// Skia (the renderer of Chrome) places glyphs.
pub const phases = 4;

/// Where a glyph whose pen is at `x` is drawn: a whole pixel, and the
/// nearest of `phases` past it.
pub const Phase = struct {
    whole: f32,
    phase: u8,

    pub fn of(x: f32) Phase {
        const q = @round(x * phases);
        const whole = @floor(q / phases);
        return .{ .whole = whole, .phase = @intFromFloat(q - whole * phases) };
    }

    /// How far right the glyph is shifted, in pixels.
    pub fn shift(self: Phase) f32 {
        return @as(f32, @floatFromInt(self.phase)) / phases;
    }
};

/// A run in `runs`: its string, and the bits of the pen it starts at in its
/// line, 0 with whole-pixel advances, where only a tab depends on it.
pub const RunKey = struct { string: []const u8, base_bits: u32 };

const RunKeyContext = struct {
    pub fn hash(_: RunKeyContext, k: RunKey) u64 {
        return std.hash.Wyhash.hash(k.base_bits, k.string);
    }

    pub fn eql(_: RunKeyContext, a: RunKey, b: RunKey) bool {
        return a.base_bits == b.base_bits and std.mem.eql(u8, a.string, b.string);
    }
};

em_px: f32,
metrics: types.Metrics,
flags: types.RasterFlags,
/// Codepoints, `invalid_key`, or `alternateKey`s, at a phase, to their
/// glyphs (`FNT_RasterCacheInfo`), with advances in whole pixels unless the
/// flags ask otherwise.
glyphs: std.AutoHashMapUnmanaged(GlyphKey, GlyphCache.Glyph) = .empty,
/// Emoji of several characters to their glyphs; keys and values are owned.
sequences: std.StringHashMapUnmanaged([]const sequence.Part) = .empty,
/// In the cache's frame arena, valid while `run_frame` is the cache's frame.
runs: std.HashMapUnmanaged(RunKey, types.Run, RunKeyContext, std.hash_map.default_max_load_percentage) = .empty,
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
