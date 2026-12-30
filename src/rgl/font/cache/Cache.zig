//! The font cache: the fonts opened by path or from memory, each font's
//! glyphs per size and raster flags, placed on the pages of one
//! `GlyphCache`, and the runs of text made this frame. No state outside the value.
//! Beyond the reference, a character a font has no glyph for is drawn with
//! the first of `setFallbacks`' fonts that has one, then, with
//! `useSystemFallback`, with the font the system draws it with.
//!
//! After `FNT_State`, the font tags, `fnt_hash2style_from_tag_size_flags`,
//! `fnt_metrics_from_tag_size`, `fnt_init`, `fnt_reset` and `fnt_frame`
//! (`src/font_cache/font_cache.h`, `font_cache.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const sysinfo = @import("builtin");
const types = @import("types.zig");
const run = @import("run.zig");
const measure = @import("measure.zig");
const GlyphCache = @import("../render/GlyphCache.zig");
const cells = @import("../cells/__root__.zig");
const coverage = @import("../render/coverage.zig");
const color = @import("../render/color/__root__.zig");
const emoji = @import("../shape/emoji.zig");
const Face = @import("Face.zig");
const Style = @import("Style.zig");
const FontFallback = if (sysinfo.target.os.tag == .windows) @import("../../../_os/windows/FontFallback.zig") else struct {};
const system_fonts = if (sysinfo.target.os.tag == .windows) @import("../../../_os/windows/fonts.zig") else struct {};

const Allocator = std.mem.Allocator;
const Coverage = @import("../../image.zig").Image(u8);
const GlyphIndex = @import("../sfnt/types.zig").GlyphIndex;
const Tag = types.Tag;

const Cache = @This();

gpa: Allocator,
/// The runs and their pieces, dropped by `frame`.
frame_arena: std.heap.ArenaAllocator,
frame_index: u64 = 1,
/// Indexed by tag; never moved or dropped before `deinit`.
faces: std.ArrayList(*Face) = .empty,
/// Keys are the faces' paths.
paths: std.StringHashMapUnmanaged(Tag) = .empty,
datas: std.AutoHashMapUnmanaged(DataKey, Tag) = .empty,
styles: std.AutoHashMapUnmanaged(Style.Key, *Style) = .empty,
/// What fills a cell whole, whatever the font (`cellGlyph`).
cell_glyphs: std.AutoHashMapUnmanaged(CellKey, GlyphCache.Glyph) = .empty,
atlas: GlyphCache = .init(atlas_options),
/// Looked in, in order, for what a font lacks (`setFallbacks`).
fallbacks: std.ArrayList(Tag) = .empty,
/// The OpenType features of runs with `RasterFlags.features`, as
/// `setFeatures` set them; null for `default_features`.
own_features: ?[]const [4]u8 = null,
system: ?SystemFallback = null,

const SystemFallback = struct {
    io: std.Io,
    fonts: FontFallback,
    /// Codepoints a font lacked to the font that has them; null for none.
    found: std.AutoHashMapUnmanaged(u21, ?Scaled) = .empty,
};

/// A fallback font, and what the text's size is multiplied by for it.
const Scaled = struct { tag: Tag, scale: f32 };

const DataKey = struct { ptr: usize, len: usize };

const CellKey = struct { codepoint: u21, width: u16, height: u16 };

/// The reference's atlases: 1024 pixels each way, 64 at most, and 2 free
/// pixels right of and below each glyph.
const atlas_options: GlyphCache.Options = .{ .page_size = 1024, .max_page_size = 1024, .max_pages = 64, .padding = 2 };

/// The largest font file read.
pub const max_font_bytes = 64 << 20;

pub const OpenError = Face.Error || error{ FontNotFound, FontUnreadable };
pub const Error = GlyphCache.Error;

/// `fnt_init`
pub fn init(gpa: Allocator) Cache {
    return .{ .gpa = gpa, .frame_arena = .init(gpa) };
}

pub fn deinit(self: *Cache) void {
    self.reset();
    self.styles.deinit(self.gpa);
    self.cell_glyphs.deinit(self.gpa);
    self.atlas.deinit(self.gpa);
    for (self.faces.items) |face| face.destroy(self.gpa);
    self.faces.deinit(self.gpa);
    self.paths.deinit(self.gpa);
    self.datas.deinit(self.gpa);
    self.frame_arena.deinit();
    self.fallbacks.deinit(self.gpa);
    if (self.own_features) |f| self.gpa.free(f);
    if (sysinfo.target.os.tag == .windows) if (self.system) |*f| {
        f.found.deinit(self.gpa);
        f.fonts.close();
    };
    self.* = undefined;
}

/// From now on a character a font has no glyph for is drawn with the first
/// of `tags` that has one, instead of those set before. A character that is
/// text unless a selector says otherwise (a heart, a check mark) takes a
/// glyph in colors only where no font, the system's included, has an outline.
pub fn setFallbacks(self: *Cache, tags: []const Tag) Allocator.Error!void {
    const own = try self.gpa.dupe(Tag, tags);
    self.fallbacks.deinit(self.gpa);
    self.fallbacks = .fromOwnedSlice(own);
    self.reset();
}

/// The features of runs with `RasterFlags.features` unless `setFeatures`
/// says otherwise: contextual alternates.
pub const default_features = [_][4]u8{"calt".*};

/// From now on runs with `RasterFlags.features` draw the font's glyphs by
/// the OpenType features `tags` (`liga`, `ss01`, `cv02`), applied in the
/// order of the font's lookups as HarfBuzz does; a tag the font lacks does
/// nothing. Runs made before in this frame are made again.
pub fn setFeatures(self: *Cache, tags: []const [4]u8) Allocator.Error!void {
    const own = try self.gpa.dupe([4]u8, tags);
    if (self.own_features) |f| self.gpa.free(f);
    self.own_features = own;
    for (self.faces.items) |face| face.alternates.reset(self.gpa);
    var it = self.styles.valueIterator();
    while (it.next()) |style| style.*.run_frame = 0;
}

/// The features of runs with `RasterFlags.features`.
pub fn features(self: *const Cache) []const [4]u8 {
    return self.own_features orelse &default_features;
}

/// From now on a character neither a font nor `setFallbacks`' have a glyph
/// for is drawn with the font the system draws it with (DirectWrite's on
/// Windows), read through `io`, which must outlive the cache; where the
/// system gives none, the missing glyph stays. `NoFontFallback` where the
/// system has no such answer.
pub fn useSystemFallback(self: *Cache, io: std.Io) error{NoFontFallback}!void {
    if (sysinfo.target.os.tag != .windows) return error.NoFontFallback;
    if (self.system == null) self.system = .{ .io = io, .fonts = try .open() };
    self.reset();
}

/// Drops this frame's runs, runs made before invalid after (`fnt_frame`),
/// and the fonts' alternates of lines not drawn in it or the one before.
pub fn frame(self: *Cache) void {
    self.frame_index += 1;
    for (self.faces.items) |face| face.alternates.frame(self.gpa);
    _ = self.frame_arena.reset(.retain_capacity);
}

/// Drops every glyph, atlas and run, keeping the fonts and their tags
/// (`fnt_reset`). Runs made before are invalid after.
pub fn reset(self: *Cache) void {
    var it = self.styles.valueIterator();
    while (it.next()) |style| style.*.destroy(self.gpa);
    self.styles.clearRetainingCapacity();
    self.cell_glyphs.clearRetainingCapacity();
    self.atlas.reset(self.gpa);
}

/// The font at `path`, opened once (`fnt_tag_from_path`). Where no file
/// is, a name without a folder is looked for among the system's fonts,
/// as the reference's font provider does, and by its family as well on
/// Windows (`rstd.windows.fonts`). Unlike the reference, a font that cannot
/// be read or parsed is an error. Paths on Windows are one in any case.
pub fn tagFromPath(self: *Cache, io: std.Io, path: []const u8) OpenError!Tag {
    if (self.paths.get(path)) |tag| return tag;
    if (sysinfo.target.os.tag == .windows) {
        var it = self.paths.iterator();
        while (it.next()) |e| if (std.ascii.eqlIgnoreCase(e.key_ptr.*, path)) return e.value_ptr.*;
    }
    const data = std.Io.Dir.cwd().readFileAlloc(io, path, self.gpa, .limited(max_font_bytes)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound => return self.tagFromSystem(io, path),
        else => return error.FontUnreadable,
    };
    const face = face: {
        errdefer self.gpa.free(data);
        break :face try Face.create(self.gpa, data, true, path, 0);
    };
    errdefer face.destroy(self.gpa);
    try self.paths.ensureUnusedCapacity(self.gpa, 1);
    const tag = try self.addFace(face);
    self.paths.putAssumeCapacityNoClobber(face.path, tag);
    return tag;
}

/// The system's font `name`, by the path it was found at.
fn tagFromSystem(self: *Cache, io: std.Io, name: []const u8) OpenError!Tag {
    if (sysinfo.target.os.tag != .windows) return error.FontNotFound;
    const found = try system_fonts.find(self.gpa, name) orelse return error.FontNotFound;
    defer self.gpa.free(found);
    return self.tagFromPath(io, found);
}

/// The font `index` of the collection at `path`, opened once.
fn tagFromCollection(self: *Cache, io: std.Io, path: []const u8, index: u32) OpenError!Tag {
    if (index == 0) return self.tagFromPath(io, path);
    for (self.faces.items, 0..) |face, i| {
        if (face.index == index and std.ascii.eqlIgnoreCase(face.path, path)) return @fromBackingInt(@intCast(i));
    }
    const data = std.Io.Dir.cwd().readFileAlloc(io, path, self.gpa, .limited(max_font_bytes)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.FontUnreadable,
    };
    const face = face: {
        errdefer self.gpa.free(data);
        break :face try Face.create(self.gpa, data, true, path, index);
    };
    errdefer face.destroy(self.gpa);
    return self.addFace(face);
}

/// The font the system draws `codepoint` with, if it has a glyph for it.
fn systemFallbackOf(self: *Cache, codepoint: u21) Allocator.Error!?Scaled {
    if (sysinfo.target.os.tag != .windows) return null;
    const f = if (self.system) |*f| f else return null;
    if (f.found.get(codepoint)) |s| return s;
    try f.found.ensureUnusedCapacity(self.gpa, 1);
    const s: ?Scaled = s: {
        const named = try f.fonts.find(self.gpa, codepoint) orelse break :s null;
        defer self.gpa.free(named.path);
        const tag = self.tagFromCollection(f.io, named.path, named.index) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // a font rgl cannot read is as none
            error.FontNotFound, error.FontUnreadable, error.FontInvalid => break :s null,
        };
        if (self.faceOf(tag).sfnt.getGlyphIndex(codepoint) == null) break :s null;
        break :s .{ .tag = tag, .scale = named.scale };
    };
    f.found.putAssumeCapacityNoClobber(codepoint, s);
    return s;
}

/// A font a glyph may come from.
pub const Source = struct {
    face: *Face,
    /// What the text's size is multiplied by for it.
    scale: f32 = 1,
    /// Draw its glyph by its outline though the font has colors for it.
    plain: bool = false,

    /// Whether `glyph` can be drawn `as` asked, set to do so: as an emoji
    /// where the font has colors for it, as text where it has none or an
    /// outline as well.
    pub fn present(self: *Source, glyph: GlyphIndex, as: emoji.Presentation) bool {
        const colored = color.has(&self.face.sfnt, glyph);
        if (as == .emoji) return colored;
        self.plain = colored and self.face.sfnt.getGlyphBoundingBox(glyph) != null;
        return !colored or self.plain;
    }
};

/// The fonts to look for a character's glyph in, in order.
pub const Fonts = struct {
    cache: *Cache,
    face: *Face,
    codepoint: u21,
    at: usize = 0,

    pub fn next(self: *Fonts) Allocator.Error!?Source {
        defer self.at += 1;
        if (self.at == 0) return .{ .face = self.face };
        const tags = self.cache.fallbacks.items;
        if (self.at <= tags.len) return .{ .face = self.cache.faceOf(tags[self.at - 1]) };
        if (self.at > tags.len + 1) return null;
        const s = try self.cache.systemFallbackOf(self.codepoint) orelse return null;
        return .{ .face = self.cache.faceOf(s.tag), .scale = s.scale };
    }
};

/// The text's own font `face`, then the fallbacks, the system's for
/// `codepoint` last.
pub fn fontsFor(self: *Cache, face: *Face, codepoint: u21) Fonts {
    return .{ .cache = self, .face = face, .codepoint = codepoint };
}

/// Whether the font itself has a glyph for `codepoint`, not a fallback.
pub fn hasGlyph(self: *const Cache, tag: Tag, codepoint: u21) bool {
    return self.faceOf(tag).sfnt.getGlyphIndex(codepoint) != null;
}

/// The font in `data`, which must outlive the cache, opened once per slice
/// (`fnt_tag_from_static_data_string`).
pub fn tagFromData(self: *Cache, data: []const u8) Face.Error!Tag {
    const key: DataKey = .{ .ptr = @intFromPtr(data.ptr), .len = data.len };
    if (self.datas.get(key)) |tag| return tag;
    const face = try Face.create(self.gpa, data, false, "", 0);
    errdefer face.destroy(self.gpa);
    try self.datas.ensureUnusedCapacity(self.gpa, 1);
    const tag = try self.addFace(face);
    self.datas.putAssumeCapacityNoClobber(key, tag);
    return tag;
}

/// The path a font was opened from; empty for one from memory
/// (`fnt_path_from_tag`).
pub fn pathFromTag(self: *const Cache, tag: Tag) []const u8 {
    return self.faceOf(tag).path;
}

/// The metrics at `size` points (`fnt_metrics_from_tag_size`).
pub fn metrics(self: *const Cache, tag: Tag, size: f32) types.Metrics {
    return self.faceOf(tag).metrics(size);
}

pub const runFromString = run.fromString;
pub const runFromStringIn = run.fromStringIn;
pub const dimFromString = measure.dimFromString;
pub const dimFromStrings = measure.dimFromStrings;
pub const columnSize = measure.columnSize;
pub const charPosFromX = measure.charPosFromX;
pub const placeOf = measure.placeOf;
pub const wrappedLines = measure.wrappedLines;

/// Panics on a tag this cache did not make: a caller's broken invariant.
pub fn faceOf(self: *const Cache, tag: Tag) *Face {
    const i = @backingInt(tag);
    if (i >= self.faces.items.len) @panic("font tag from another cache");
    return self.faces.items[i];
}

/// The style of `tag` at `size` with `flags`, made on first use
/// (`fnt_hash2style_from_tag_size_flags`); one for runs with features and
/// without, whose glyphs are the same.
pub fn styleOf(self: *Cache, tag: Tag, size: f32, flags: types.RasterFlags) Allocator.Error!*Style {
    var raster = flags;
    raster.features = false;
    const key: Style.Key = .{ .tag = tag, .size_bits = @bitCast(size), .flags = raster };
    const entry = try self.styles.getOrPut(self.gpa, key);
    if (entry.found_existing) return entry.value_ptr.*;
    errdefer self.styles.removeByPtr(entry.key_ptr);
    entry.value_ptr.* = try Style.create(self.gpa, types.emPixels(size), self.metrics(tag, size), raster);
    return entry.value_ptr.*;
}

/// `codepoint`'s glyph in `style`, a fallback font's on the same baseline
/// when the font has none, or the font's missing glyph when neither has it
/// or `codepoint` is null (bytes that are not UTF-8), shifted right by
/// `phase` of `Style.phases`, rasterized and placed on first use. A glyph
/// in colors or that draws nothing is the same at every phase: phase 0's.
pub fn glyphOf(self: *Cache, style: *Style, face: *Face, codepoint: ?u21, phase: u8) Error!GlyphCache.Glyph {
    const key: Style.GlyphKey = .{ .key = codepoint orelse Style.invalid_key, .phase = phase };
    if (style.glyphs.get(key)) |g| return g;
    if (phase != 0) {
        const whole = try self.glyphOf(style, face, codepoint, 0);
        if (!isPhased(whole)) return whole;
    }
    try style.glyphs.ensureUnusedCapacity(self.gpa, 1);
    var from: Source = .{ .face = face };
    var gid: GlyphIndex = .notdef;
    if (codepoint) |cp| {
        var fonts = self.fontsFor(face, cp);
        const as_text = !emoji.isEmojiByDefault(cp);
        while (try fonts.next()) |font| {
            const own = font.face.sfnt.getGlyphIndex(cp) orelse continue;
            var source = font;
            const unasked = as_text and font.face != face and !source.present(own, .text);
            // the first in colors only stands until one that is not is found
            if (unasked and gid != .notdef) continue;
            from = source;
            gid = own;
            if (!unasked) break;
        }
    }
    const g = try self.rasterize(style, from, gid, 1, 1, phase);
    style.glyphs.putAssumeCapacityNoClobber(key, g);
    return g;
}

/// The glyph `gid` of `face` itself in `style`, which its features put in
/// the place of a character, or of `span` of them for a ligature, at
/// `phase` as `glyphOf`, rasterized and placed on first use.
pub fn alternateGlyph(self: *Cache, style: *Style, face: *Face, gid: GlyphIndex, span: usize, phase: u8) Error!GlyphCache.Glyph {
    const key: Style.GlyphKey = .{ .key = Style.alternateKey(gid), .phase = phase };
    if (style.glyphs.get(key)) |g| return g;
    if (phase != 0) {
        const whole = try self.alternateGlyph(style, face, gid, span, 0);
        if (!isPhased(whole)) return whole;
    }
    try style.glyphs.ensureUnusedCapacity(self.gpa, 1);
    const g = try self.rasterize(style, .{ .face = face }, gid, 1, span, phase);
    style.glyphs.putAssumeCapacityNoClobber(key, g);
    return g;
}

/// `codepoint` drawn to fill a cell of `width` by `height` pixels, on the
/// pages with the fonts' glyphs, made on first use; null for a character
/// `font.cells` does not draw.
pub fn cellGlyph(self: *Cache, codepoint: u21, width: u16, height: u16) Allocator.Error!?GlyphCache.Glyph {
    if (!cells.has(codepoint)) return null;
    const key: CellKey = .{ .codepoint = codepoint, .width = width, .height = height };
    if (self.cell_glyphs.get(key)) |g| return g;
    try self.cell_glyphs.ensureUnusedCapacity(self.gpa, 1);
    var mask: Coverage = try .init(self.gpa, width, height, 0);
    defer mask.deinit(self.gpa);
    cells.draw(mask, codepoint);
    const g = try self.atlas.addMask(self.gpa, mask);
    self.cell_glyphs.putAssumeCapacityNoClobber(key, g);
    return g;
}

/// Whether a glyph's pixels are rasterized again for each phase: not one in
/// colors, or one that draws nothing.
pub fn isPhased(g: GlyphCache.Glyph) bool {
    return g.page != null and !g.colored;
}

/// The glyph `gid` of `from` in `style`, one of `share` that stand in the
/// place of one, or one that stands in the place of `span` (a ligature),
/// shifted right by `phase` of `Style.phases` unless it is in colors,
/// placed on the pages; its advance is in whole pixels unless `style`'s
/// flags ask for the font's own.
pub fn rasterize(self: *Cache, style: *const Style, from: Source, gid: GlyphIndex, share: usize, span: usize, phase: u8) Error!GlyphCache.Glyph {
    // the reference rasterizes nothing at a size of 0 or less
    if (style.em_px <= 0) return .{};
    var em_px = style.em_px * from.scale;
    // an emoji as high as its font's line may be higher than the text's
    if (!from.plain and color.has(&from.face.sfnt, gid)) {
        const line = (from.face.ascent + from.face.descent) * em_px / from.face.units_per_em;
        const own = style.metrics.ascent + style.metrics.descent;
        if (own > 0 and line > own) em_px *= own / line;
    }
    if (style.flags.max_advance > 0) {
        const max = @as(f32, @floatFromInt(style.flags.max_advance * span)) / @as(f32, @floatFromInt(share));
        const advance = @as(f32, @floatFromInt(from.face.sfnt.getGlyphMetrics(gid).advance_width)) * em_px / from.face.units_per_em;
        // half a pixel more rounds to it
        if (advance >= max + 0.5) em_px *= max / advance;
    }
    const scale = em_px / from.face.units_per_em;
    const hinting: ?GlyphCache.Hinting = if (style.flags.hinted) .{
        .font = &from.face.hinter,
        // the size itself, as the reference's provider hints
        .size = @intFromFloat(std.math.clamp(@round(em_px * 64), 64, 0xFFFF << 6)),
        .opts = .{ .target = if (style.flags.smooth) .light else .normal },
    } else null;
    const cov = coverageOf(style.flags);
    const shift = @as(f32, @floatFromInt(phase)) / Style.phases;
    var g = if (from.plain) try self.atlas.addPlain(self.gpa, from.face.sfnt, gid, scale, hinting, cov, shift) else try self.atlas.addWith(self.gpa, from.face.sfnt, gid, scale, hinting, cov, shift);
    // without whole pixels, the font's own advance, whatever the hinter's
    g.advance = if (style.flags.whole_pixel_advance) @round(g.advance) else @as(f32, @floatFromInt(from.face.sfnt.getGlyphMetrics(gid).advance_width)) * scale;
    return g;
}

/// What the reference's glyphs get from DirectWrite for `flags`
/// (`font_provider_dwrite.c` `fp_init` and `fp_raster`): smooth is
/// `NATURAL_SYMMETRIC`, antialiased both ways, drawn with gamma 1.5; not
/// smooth is `GDI_NATURAL`, antialiased across only, where DirectWrite
/// ignores the gamma asked and draws with about 1.2. The enhanced contrast
/// asked does nothing to the white text the provider draws. Measured on
/// Windows 11 (issue N260).
fn coverageOf(flags: types.RasterFlags) coverage.Options {
    if (flags.smooth) return .{ .antialias = .grayscale, .gamma = 1.5 };
    return .{ .antialias = .horizontal, .gamma = 1.2 };
}

fn addFace(self: *Cache, face: *Face) Allocator.Error!Tag {
    const tag: Tag = @fromBackingInt(@intCast(self.faces.items.len));
    try self.faces.append(self.gpa, face);
    return tag;
}
