const std = @import("std");
const zigstd = @import("../../../zigstd.zig");
const Allocator = zigstd.Allocator;

const Sfnt = @import("../sfnt/Sfnt.zig");
const types = @import("../sfnt/types.zig");
const GlyphIndex = types.GlyphIndex;
const pack = @import("../../pack.zig");
const Coverage = @import("../../image.zig").Image(u8);
const RgbaImage = @import("../../image.zig").RgbaImage;
const RGBA = @import("../../color/__root__.zig").RGBA;
const rasterize = @import("rasterize.zig");
const color_glyph = @import("color/__root__.zig");
const hint = @import("../hint/__root__.zig");
const test_font = @import("_test/font.zig");

// A persistent, incrementally-populated glyph atlas: unlike
// render/atlas.zig's buildTextAtlas (which rasterizes and packs every glyph
// from scratch on every call), a GlyphCache rasterizes a glyph once and
// reuses its placement for as long as the cache lives. `getOrAdd` remembers
// glyphs by index alone, so one cache backs one (font, pixel size) pairing
// through it; `add` places glyphs of any font and size on the same pages,
// for a caller that remembers them itself (font/cache).
const Self = @This();

/// Never moved or freed before `reset` or `deinit`, and grown only outward,
/// so every placement handed out stays valid.
pages: std.ArrayList(*Page) = .empty,
locations: std.AutoHashMapUnmanaged(GlyphIndex, Glyph) = .empty,
options: Options,
/// A glyph's coverage between rasterizing and placing it.
scratch: std.ArrayList(u8) = .empty,
/// The same for a glyph drawn in colors.
color_scratch: std.ArrayList(RGBA) = .empty,

pub const Error = Allocator.Error || error{GlyphInvalid};

pub const Options = struct {
    /// A new page's width and height, in pixels.
    page_size: u32,
    /// A full page doubles, one side at a time, up to this; then another
    /// page is opened.
    max_page_size: u32 = std.math.maxInt(u32),
    /// Past these, a glyph finds no room.
    max_pages: u32 = std.math.maxInt(u32),
    /// Free pixels right of and below each glyph.
    padding: u32 = 0,
};

/// sRGB-encoded with straight alpha: white with the coverage in alpha, so
/// that a filter blending a glyph's edge with its neighbors does not darken
/// it, and a glyph drawn in colors (`Glyph.colored`) in its own.
pub const Page = struct {
    image: RgbaImage,
    packer: pack.Context,
};

pub const PixelRect = struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
};

/// A glyph rasterized and placed.
pub const Glyph = struct {
    /// Null when the glyph draws nothing or found no room.
    page: ?*const RgbaImage = null,
    /// Its part of `page`; only its size when it found no room, and empty
    /// when it draws nothing.
    rect: PixelRect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// From the pen on the baseline to the bitmap's top left, in pixels.
    bearing_x: i32 = 0,
    bearing_y: i32 = 0,
    /// In pixels; for a hinted glyph the hinter's, scaled to `Hinting.size`
    /// where the hinter took the whole ppem, as DirectWrite's GDI-compatible
    /// glyph metrics are.
    advance: f32 = 0,
    /// Its pixels have colors of their own (`COLR`); not to be tinted.
    colored: bool = false,
};

/// How `add` hints a glyph.
pub const Hinting = struct {
    font: *hint.Font,
    /// 26.6 pixels per em (`hint.Font.loadSize`).
    size: u32,
    opts: hint.Font.Options = .{},
};

/// What a colored glyph's parts in the text's color are drawn with, which
/// one placement for every text cannot know: a gray both light and dark
/// backgrounds show.
const text_gray: RGBA = .{ .r = 128, .g = 128, .b = 128, .a = 255 };

const clear: RGBA = .{ .r = 255, .g = 255, .b = 255, .a = 0 };

pub fn init(options: Options) Self {
    return .{ .options = options };
}

pub fn deinit(self: *Self, gpa: Allocator) void {
    self.reset(gpa);
    self.pages.deinit(gpa);
    self.locations.deinit(gpa);
    self.scratch.deinit(gpa);
    self.color_scratch.deinit(gpa);
    self.* = undefined;
}

/// Drops every glyph and page; placements handed out before are invalid.
pub fn reset(self: *Self, gpa: Allocator) void {
    self.locations.clearRetainingCapacity();
    for (self.pages.items) |page| {
        page.image.deinit(gpa);
        page.packer.deinit();
        gpa.destroy(page);
    }
    self.pages.clearRetainingCapacity();
}

/// `glyph` at `scale` pixels per font unit, rasterized and placed on first
/// request; later requests for the same glyph are a hashmap lookup.
pub fn getOrAdd(self: *Self, gpa: Allocator, sfnt: Sfnt, glyph: GlyphIndex, scale: f32) Error!Glyph {
    if (self.locations.get(glyph)) |g| return g;
    try self.locations.ensureUnusedCapacity(gpa, 1);
    const g = try self.add(gpa, sfnt, glyph, scale, null);
    self.locations.putAssumeCapacityNoClobber(glyph, g);
    return g;
}

/// As `getOrAdd`, the glyph hinted at `ppem` (`hint.Font`); one cache
/// still backs one font, size and hinting.
pub fn getOrAddHinted(self: *Self, gpa: Allocator, font: *hint.Font, glyph: GlyphIndex, ppem: u16, opts: hint.Font.Options) Error!Glyph {
    if (self.locations.get(glyph)) |g| return g;
    const head = font.sfnt.head orelse return error.GlyphInvalid;
    const scale = @as(f32, @floatFromInt(ppem)) / @as(f32, @floatFromInt(head.unitsPerEm()));
    try self.locations.ensureUnusedCapacity(gpa, 1);
    const g = try self.add(gpa, font.sfnt.*, glyph, scale, .{ .font = font, .size = @as(u32, ppem) << 6, .opts = opts });
    self.locations.putAssumeCapacityNoClobber(glyph, g);
    return g;
}

/// Rasterizes `glyph` at `scale` pixels per font unit, or per `hinting`
/// (unhinted at `scale` when the hinter fails on it), and places it; nothing
/// is looked up or remembered.
pub fn add(self: *Self, gpa: Allocator, sfnt: Sfnt, glyph: GlyphIndex, scale: f32, hinting: ?Hinting) Error!Glyph {
    return self.addWith(gpa, sfnt, glyph, scale, hinting, .{}, 0);
}

/// As `add`, antialiased and shaded per `cov`, and shifted right by
/// `shift_x` pixels, the bearing staying whole; a glyph the font draws in
/// colors is, unhinted and not shifted, its edges by exact area.
pub fn addWith(self: *Self, gpa: Allocator, sfnt: Sfnt, glyph: GlyphIndex, scale: f32, hinting: ?Hinting, cov: rasterize.coverage.Options, shift_x: f32) Error!Glyph {
    if (try self.addColored(gpa, sfnt, glyph, scale)) |g| return g;
    return self.addPlain(gpa, sfnt, glyph, scale, hinting, cov, shift_x);
}

/// As `addWith`, by the glyph's own outline also where the font draws it in
/// colors.
pub fn addPlain(self: *Self, gpa: Allocator, sfnt: Sfnt, glyph: GlyphIndex, scale: f32, hinting: ?Hinting, cov: rasterize.coverage.Options, shift_x: f32) Error!Glyph {
    self.scratch.clearRetainingCapacity();
    hinted: {
        const hn = hinting orelse break :hinted;
        const r = rasterize.glyphBitmapHintedShifted(hn.font, gpa, &self.scratch, @backingInt(glyph), hn.size, @intFromFloat(@round(shift_x * 64)), hn.opts, cov) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                self.scratch.clearRetainingCapacity();
                break :hinted;
            },
        };
        const advance = r.advanceAt(hn.size);
        return self.store(gpa, .{ .bearing_x = r.bitmap.off_x, .bearing_y = r.bitmap.off_y, .advance = advance }, r.bitmap.width, r.bitmap.height);
    }
    const bmp = rasterize.glyphBitmapShaded(sfnt, gpa, &self.scratch, glyph, scale, scale, shift_x, 0, cov) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.GlyphInvalid,
    };
    const advance = @as(f32, @floatFromInt(sfnt.getGlyphMetrics(glyph).advance_width)) * scale;
    return self.store(gpa, .{ .bearing_x = bmp.off_x, .bearing_y = bmp.off_y, .advance = advance }, bmp.width, bmp.height);
}

/// Places `mask`, made elsewhere, with no bearing and its width as the advance.
pub fn addMask(self: *Self, gpa: Allocator, mask: Coverage) Allocator.Error!Glyph {
    self.scratch.clearRetainingCapacity();
    try self.scratch.appendSlice(gpa, mask.data);
    return self.store(gpa, .{ .advance = @floatFromInt(mask.width) }, mask.width, mask.height);
}

/// Null when the font does not draw `glyph` in colors, or gives them wrong.
fn addColored(self: *Self, gpa: Allocator, sfnt: Sfnt, glyph: GlyphIndex, scale: f32) Allocator.Error!?Glyph {
    if (!color_glyph.has(&sfnt, glyph)) return null;
    self.color_scratch.clearRetainingCapacity();
    const drawn = color_glyph.glyphBitmap(gpa, &sfnt, &self.color_scratch, glyph, scale, text_gray) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    const bmp = drawn orelse return null;
    const advance = @as(f32, @floatFromInt(sfnt.getGlyphMetrics(glyph).advance_width)) * scale;
    return try self.store(gpa, .{ .bearing_x = bmp.off_x, .bearing_y = bmp.off_y, .advance = advance, .colored = true }, bmp.width, bmp.height);
}

/// Places the pixels in `color_scratch` when `placed` is colored, else the
/// coverage in `scratch`, `w` by `h`, when it has any and room.
fn store(self: *Self, gpa: Allocator, placed: Glyph, w: u32, h: u32) Allocator.Error!Glyph {
    var g = placed;
    if (w == 0 or h == 0) return g;
    g.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    const at = try self.place(gpa, w + self.options.padding, h + self.options.padding) orelse return g;
    if (g.colored) {
        at.page.image.blit(at.x, at.y, w, self.color_scratch.items);
    } else for (self.scratch.items, 0..) |a, i| {
        const px: u32 = @intCast(i % w);
        const py: u32 = @intCast(i / w);
        at.page.image.setPixel(at.x + px, at.y + py, .{ .r = 255, .g = 255, .b = 255, .a = a });
    }
    at.page.image.touch();
    g.page = &at.page.image;
    g.rect.x = at.x;
    g.rect.y = at.y;
    return g;
}

const Placement = struct { page: *Page, x: u32, y: u32 };

/// Room for `w` by `h` on the first page that has it, else on the last page
/// grown, else on a new page; null when none can have it.
fn place(self: *Self, gpa: Allocator, w: u32, h: u32) Allocator.Error!?Placement {
    var reach = self.options.page_size;
    while (reach <= self.options.max_page_size / 2) reach *= 2;
    if (w > reach or h > reach) return null;
    for (self.pages.items) |page| {
        if (try room(page, w, h)) |at| return at;
    }
    if (self.pages.items.len > 0) {
        if (try self.growUntilFits(gpa, self.pages.items[self.pages.items.len - 1], w, h)) |at| return at;
    }
    if (self.pages.items.len >= self.options.max_pages) return null;
    try self.pages.ensureUnusedCapacity(gpa, 1);
    const page = try gpa.create(Page);
    errdefer gpa.destroy(page);
    const size = self.options.page_size;
    var image: RgbaImage = try .init(gpa, size, size, clear);
    image.touch();
    errdefer image.deinit(gpa);
    page.* = .{ .image = image, .packer = try .init(gpa, size, size, .{}) };
    self.pages.appendAssumeCapacity(page);
    if (try room(page, w, h)) |at| return at;
    return self.growUntilFits(gpa, page, w, h);
}

fn room(page: *Page, w: u32, h: u32) Allocator.Error!?Placement {
    var rects = [_]pack.Rect{.{ .w = w, .h = h }};
    pack.pack(pack.Rect, &page.packer, &rects, .{}) catch |err| switch (err) {
        error.NoSpaceLeft => return null,
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .{ .page = page, .x = @intCast(rects[0].x), .y = @intCast(rects[0].y) };
}

fn growUntilFits(self: *Self, gpa: Allocator, page: *Page, w: u32, h: u32) Allocator.Error!?Placement {
    while (try self.grow(gpa, page)) {
        if (try room(page, w, h)) |at| return at;
    }
    return null;
}

/// Doubles whichever dimension keeps the page closer to square, within
/// `max_page_size`; false when neither can. Existing pixel content and every
/// placement stay valid: growth only ever extends the page outward from the
/// already-used top-left corner, so nothing already placed ever needs to
/// move. Only the newly-added strip is pushed onto the packer's free-space
/// list; not a full re-pack.
fn grow(self: *Self, gpa: Allocator, page: *Page) Allocator.Error!bool {
    const width = page.image.width;
    const height = page.image.height;
    const can_width = width <= self.options.max_page_size / 2;
    const can_height = height <= self.options.max_page_size / 2;
    if (!can_width and !can_height) return false;
    const grow_width = can_width and (width <= height or !can_height);
    const new_width: u32 = if (grow_width) width * 2 else width;
    const new_height: u32 = if (grow_width) height else height * 2;

    var grown: RgbaImage = try .init(gpa, new_width, new_height, clear);
    grown.touch();
    for (0..height) |y| @memcpy(grown.row(@intCast(y))[0..width], page.image.row(@intCast(y)));
    const new_area: pack.Rect = if (grow_width)
        .{ .x = @intCast(width), .y = 0, .w = @intCast(width), .h = @intCast(height) }
    else
        .{ .x = 0, .y = @intCast(height), .w = @intCast(new_width), .h = @intCast(height) };
    page.packer.list.append(page.packer.allocator, new_area) catch |err| {
        grown.deinit(gpa);
        return err;
    };
    page.image.deinit(gpa);
    page.image = grown;
    return true;
}

test "GlyphCache.getOrAdd caches a glyph's placement across repeated calls" {
    const alloc = zigstd.testAllocator;
    const font_bytes = try test_font.build(alloc);
    defer alloc.free(font_bytes);
    const sfnt = try Sfnt.init(alloc, font_bytes, .{ .check = true });

    var cache: Self = .init(.{ .page_size = 256 });
    defer cache.deinit(alloc);

    const glyph: GlyphIndex = @fromBackingInt(@intCast(1));
    const first = (try cache.getOrAdd(alloc, sfnt, glyph, 1.0)).rect;
    try zigstd.testExpectEqual(@as(u32, 200), first.w);
    try zigstd.testExpectEqual(@as(u32, 300), first.h);

    try zigstd.testExpectEqual(@as(usize, 1), cache.locations.count());
    const second = (try cache.getOrAdd(alloc, sfnt, glyph, 1.0)).rect;
    try zigstd.testExpectEqual(first.x, second.x);
    try zigstd.testExpectEqual(first.y, second.y);
    try zigstd.testExpectEqual(@as(usize, 1), cache.locations.count());
}

test "GlyphCache.getOrAdd returns no page and caches the miss for a glyph with no visible outline" {
    const alloc = zigstd.testAllocator;
    const font_bytes = try test_font.build(alloc);
    defer alloc.free(font_bytes);
    const sfnt = try Sfnt.init(alloc, font_bytes, .{ .check = true });

    var cache: Self = .init(.{ .page_size = 256 });
    defer cache.deinit(alloc);

    const space: GlyphIndex = @fromBackingInt(@intCast(2));
    try zigstd.testExpectEqual(@as(?*const RgbaImage, null), (try cache.getOrAdd(alloc, sfnt, space, 1.0)).page);
    try zigstd.testExpectEqual(@as(usize, 1), cache.locations.count());
    try zigstd.testExpectEqual(@as(?*const RgbaImage, null), (try cache.getOrAdd(alloc, sfnt, space, 1.0)).page);
}

test "GlyphCache grows the canvas to fit a glyph larger than the initial size, preserving its pixels" {
    const alloc = zigstd.testAllocator;
    const font_bytes = try test_font.build(alloc);
    defer alloc.free(font_bytes);
    const sfnt = try Sfnt.init(alloc, font_bytes, .{ .check = true });

    // A 200x300px bitmap (scale 1.0) can't possibly fit an 8x8 canvas, so
    // this forces several grow() doublings before the first placement.
    var cache: Self = .init(.{ .page_size = 8 });
    defer cache.deinit(alloc);

    const glyph: GlyphIndex = @fromBackingInt(@intCast(1));
    const rect = (try cache.getOrAdd(alloc, sfnt, glyph, 1.0)).rect;
    const stamp = cache.pages.items[0].image.stamp orelse return error.TestUnexpectedResult;
    try zigstd.testExpectEqual(@as(u32, 200), rect.w);
    try zigstd.testExpectEqual(@as(u32, 300), rect.h);
    const atlas = cache.pages.items[0].image;
    try zigstd.testExpectTrue(atlas.width >= rect.x + rect.w);
    try zigstd.testExpectTrue(atlas.height >= rect.y + rect.h);

    // A fully-covered interior pixel of the rasterized box should have
    // landed intact at its placement in the (grown) atlas.
    const mid_x = rect.x + rect.w / 2;
    const mid_y = rect.y + rect.h / 2;
    try zigstd.testExpectTrue(atlas.getPixel(mid_x, mid_y).a > 0);

    // another glyph placed changes the page's stamp, for the textures made of it
    _ = try cache.add(alloc, sfnt, glyph, 0.5, null);
    try zigstd.testExpectTrue(cache.pages.items[0].image.stamp != stamp);
}

test "GlyphCache with pages of a fixed size opens another, up to its most" {
    const alloc = zigstd.testAllocator;
    const font_bytes = try test_font.build(alloc);
    defer alloc.free(font_bytes);
    const sfnt = try Sfnt.init(alloc, font_bytes, .{ .check = true });

    // one 200x300 glyph and its padding a page
    var cache: Self = .init(.{ .page_size = 320, .max_page_size = 320, .max_pages = 2, .padding = 2 });
    defer cache.deinit(alloc);
    const glyph: GlyphIndex = @fromBackingInt(@intCast(1));
    const a = try cache.add(alloc, sfnt, glyph, 1.0, null);
    const b = try cache.add(alloc, sfnt, glyph, 1.0, null);
    try zigstd.testExpectTrue(a.page != null and b.page != null and a.page != b.page);
    try zigstd.testExpectEqual(@as(f32, 250), a.advance);
    const c = try cache.add(alloc, sfnt, glyph, 1.0, null);
    try zigstd.testExpectEqual(@as(?*const RgbaImage, null), c.page);
    try zigstd.testExpectEqual(@as(u32, 200), c.rect.w);
    // too big for any page
    try zigstd.testExpectEqual(@as(?*const RgbaImage, null), (try cache.add(alloc, sfnt, glyph, 2.0, null)).page);
    try zigstd.testExpectEqual(@as(usize, 2), cache.pages.items.len);
}
