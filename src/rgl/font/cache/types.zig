//! The font cache's plain types: a font's tag, the raster flags, metrics at
//! a size, and a run of text as pieces of atlas textures.
//!
//! After `FNT_RasterFlags`, `FNT_Tag`, `FNT_Piece`, `FNT_Run`,
//! `FNT_Metrics` and `fnt_line_height_from_metrics`
//! (`src/font_cache/font_cache.h`, `font_cache.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const rstd = @import("rstd");
const Bounds = rstd.rgl.rect.Bounds;
const PointF32 = rstd.rgl.geometry.PointF32;
const RgbaImage = @import("../../image.zig").RgbaImage;

/// How glyphs are rasterized (`FNT_RasterFlags`).
pub const RasterFlags = struct {
    /// Antialiased both ways, else across only; with `hinted`, hinted
    /// lightly (vertically only).
    smooth: bool = false,
    /// Fitted to the pixel grid by the font's hints or the autohinter.
    hinted: bool = false,
    /// In pixels; a glyph that advances further, or an emoji's glyphs
    /// together, is drawn smaller to fit. None at 0. Beyond the reference:
    /// a terminal's cells do not grow with a fallback font's glyphs.
    max_advance: u16 = 0,
    /// Beyond the reference: glyphs as the cache's OpenType features
    /// (`Cache.setFeatures`; contextual alternates by default) pick them by
    /// the characters around each (`Alternates`). Measuring a string passes
    /// it over, and every character keeps its own advance.
    features: bool = false,
    /// Advances rounded to whole pixels, as the reference rounds them, so
    /// that cells tile (a terminal). Beyond the reference, false: each glyph
    /// advances by the font's own advance and is drawn at the quarter pixel
    /// nearest its pen (`Style.phases`), as browsers place text. Measuring
    /// takes this flag of the text measured.
    whole_pixel_advance: bool = true,
};

/// The line a string is part of, which a font's features look at
/// around it: the string is `line[start..][0..string.len]`.
pub const Context = struct {
    line: []const u8,
    start: usize,
};

/// A font a `Cache` opened; valid for that cache's whole life
/// (`FNT_Tag`; the reference's zero tag is `null` here).
pub const Tag = enum(u32) { _ };

/// One codepoint's glyph in a run, or one emoji's of several (`FNT_Piece`).
pub const Piece = struct {
    /// A `GlyphCache` page, sRGB-encoded white with the coverage in alpha,
    /// or the colors of a `colored` glyph; null for a glyph that draws
    /// nothing (a space).
    texture: ?*const RgbaImage,
    /// The glyph's part of `texture`, in its pixels.
    subrect: Bounds,
    /// From the pen on the baseline to the top left of `subrect`'s pixels.
    /// Without whole-pixel advances it holds the pen's fraction too, so
    /// that the pixels land on whole pixels where the line starts on one.
    offset: PointF32,
    advance: f32,
    /// The bytes of the string the piece stands for.
    decode_size: u16,
    /// Drawn in its own colors, not the text's (an emoji).
    colored: bool = false,
};

/// A string's pieces, its size and its font's ascent and descent at the
/// size asked (`FNT_Run`).
pub const Run = struct {
    pieces: []const Piece = &.{},
    /// The sum of the advances; the line's height when a glyph is visible.
    dim: PointF32 = .zero,
    ascent: f32 = 0,
    /// Below the baseline, positive.
    descent: f32 = 0,
};

/// A font's metrics at a size, in pixels (`FNT_Metrics`).
pub const Metrics = struct {
    ascent: f32 = 0,
    /// Below the baseline, positive.
    descent: f32 = 0,
    line_gap: f32 = 0,
    capital_height: f32 = 0,
    /// How far the font's highest glyph rises above the baseline, which
    /// accents and symbols may take above the ascent.
    top: f32 = 0,

    /// `fnt_line_height_from_metrics`
    pub fn lineHeight(self: Metrics) f32 {
        return self.ascent + self.descent + self.line_gap;
    }
};

/// The em in pixels at `size` points on a 96 DPI screen, as the reference's
/// font provider rasterizes (`floor_f32(size)`, then `size * 96/72`).
pub fn emPixels(size: f32) f32 {
    return @floor(size) * 96.0 / 72.0;
}
