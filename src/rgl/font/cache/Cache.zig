//! The font cache: the fonts opened by path or from memory, each font's
//! glyphs per size and raster flags, placed on the pages of one
//! `GlyphCache`, and the runs of text made this frame. No state outside the value.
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
const composite = @import("composite.zig");
const GlyphCache = @import("../render/GlyphCache.zig");
const coverage = @import("../render/coverage.zig");
const Face = @import("Face.zig");
const Style = @import("Style.zig");
const system_fonts = if (sysinfo.target.os.tag == .windows) @import("../../../_os/windows/fonts.zig") else struct {};

const Allocator = std.mem.Allocator;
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
atlas: GlyphCache = .init(atlas_options),

const DataKey = struct { ptr: usize, len: usize };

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
    self.atlas.deinit(self.gpa);
    for (self.faces.items) |face| face.destroy(self.gpa);
    self.faces.deinit(self.gpa);
    self.paths.deinit(self.gpa);
    self.datas.deinit(self.gpa);
    self.frame_arena.deinit();
    self.* = undefined;
}

/// Drops this frame's runs; runs made before are invalid after (`fnt_frame`).
pub fn frame(self: *Cache) void {
    self.frame_index += 1;
    _ = self.frame_arena.reset(.retain_capacity);
}

/// Drops every glyph, atlas and run, keeping the fonts and their tags
/// (`fnt_reset`). Runs made before are invalid after.
pub fn reset(self: *Cache) void {
    var it = self.styles.valueIterator();
    while (it.next()) |style| style.*.destroy(self.gpa);
    self.styles.clearRetainingCapacity();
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
        break :face try Face.create(self.gpa, data, true, path);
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

/// The font in `data`, which must outlive the cache, opened once per slice
/// (`fnt_tag_from_static_data_string`).
pub fn tagFromData(self: *Cache, data: []const u8) Face.Error!Tag {
    const key: DataKey = .{ .ptr = @intFromPtr(data.ptr), .len = data.len };
    if (self.datas.get(key)) |tag| return tag;
    const face = try Face.create(self.gpa, data, false, "");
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

pub const tagFromComposite = composite.fromMappings;
pub const runFromString = run.fromString;
pub const dimFromString = measure.dimFromString;
pub const dimFromStrings = measure.dimFromStrings;
pub const columnSize = measure.columnSize;
pub const charPosFromX = measure.charPosFromX;
pub const wrappedLines = measure.wrappedLines;

/// Panics on a tag this cache did not make: a caller's broken invariant.
pub fn faceOf(self: *const Cache, tag: Tag) *Face {
    const i = @backingInt(tag);
    if (i >= self.faces.items.len) @panic("font tag from another cache");
    return self.faces.items[i];
}

/// The style of `tag` at `size` with `flags`, made on first use
/// (`fnt_hash2style_from_tag_size_flags`).
pub fn styleOf(self: *Cache, tag: Tag, size: f32, flags: types.RasterFlags) Allocator.Error!*Style {
    const key: Style.Key = .{ .tag = tag, .size_bits = @bitCast(size), .flags = flags };
    const entry = try self.styles.getOrPut(self.gpa, key);
    if (entry.found_existing) return entry.value_ptr.*;
    errdefer self.styles.removeByPtr(entry.key_ptr);
    entry.value_ptr.* = try Style.create(self.gpa, types.emPixels(size), self.metrics(tag, size), flags);
    return entry.value_ptr.*;
}

/// `codepoint`'s glyph in `style`, or the font's missing glyph when it has
/// none or `codepoint` is null (bytes that are not UTF-8), rasterized and
/// placed on first use. A part of a composite face is its source's glyph.
pub fn glyphOf(self: *Cache, style: *Style, face: *Face, codepoint: ?u21) Error!GlyphCache.Glyph {
    const key: u32 = codepoint orelse Style.invalid_key;
    if (style.glyphs.get(key)) |g| return g;
    try style.glyphs.ensureUnusedCapacity(self.gpa, 1);
    var g: GlyphCache.Glyph = .{};
    // the reference rasterizes nothing at a size of 0 or less
    if (style.em_px > 0) {
        const part = if (codepoint) |cp| face.partOf(cp) else null;
        const src: *Face = if (part) |p| p.face else face;
        const src_cp: ?u21 = if (part) |p| p.source else codepoint;
        const gid: GlyphIndex = if (src_cp) |cp| src.sfnt.getGlyphIndex(cp) orelse .notdef else .notdef;
        const scale = style.em_px / src.units_per_em;
        const hinting: ?GlyphCache.Hinting = if (style.flags.hinted) .{
            .font = &src.hinter,
            // the size itself, as the reference's provider hints
            .size = @intFromFloat(std.math.clamp(@round(style.em_px * 64), 64, 0xFFFF << 6)),
            .opts = .{ .target = if (style.flags.smooth) .light else .normal },
        } else null;
        g = try self.atlas.addWith(self.gpa, src.sfnt, gid, scale, hinting, coverageOf(style.flags));
        g.advance = @round(g.advance);
        if (part) |p| g.bearing_y -= @intFromFloat(@round(p.rise * style.em_px));
    }
    style.glyphs.putAssumeCapacityNoClobber(key, g);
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

/// A tag for `face`, which the cache takes.
pub fn addFace(self: *Cache, face: *Face) Allocator.Error!Tag {
    const tag: Tag = @fromBackingInt(@intCast(self.faces.items.len));
    try self.faces.append(self.gpa, face);
    return tag;
}
