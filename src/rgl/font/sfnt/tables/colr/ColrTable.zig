//! `COLR`, glyphs drawn in colors (OpenType 1.9.1): in version 0 a list of
//! glyphs filled with one color each, in version 1 a graph of paints
//! (`paint.zig`). A variable font's paints are read at its default
//! instance.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.rgl.font.sfnt.types;
const Reader = @import("../Reader.zig");
const paint = @import("paint.zig");

const GlyphIndex = types.GlyphIndex;
const Paint = paint.Paint;

const ColrTable = @This();

r: Reader,

pub const Error = paint.Error;

/// Where the header's fields are.
const at = struct {
    const num_base_glyphs = 2;
    const base_glyphs = 4;
    const layer_records = 8;
    const num_layer_records = 12;
    // version 1
    const base_glyph_list = 14;
    const layer_list = 18;
    const clip_list = 22;
};

pub fn init(table_data: []const u8, check: bool) Reader.Error!ColrTable {
    if (check and table_data.len < at.base_glyph_list) return error.EndOfStream;
    return .{ .r = .{ .data = table_data } };
}

fn version(self: ColrTable) u16 {
    return self.r.int(u16, 0) catch 0;
}

/// How a glyph is drawn in colors.
pub const Root = union(enum) {
    /// Version 1: the offset of its paint, for `paintAt`.
    paint: usize,
    /// Version 0: its layers, for `layer`, the lowest first.
    layers: struct { first: u32, count: u16 },
};

/// `glyph`'s, or null when the table does not color it.
pub fn root(self: ColrTable, glyph: GlyphIndex) Error!?Root {
    const id = @backingInt(glyph);
    if (self.version() >= 1) {
        const list = try self.r.int(u32, at.base_glyph_list);
        if (list != 0) {
            const count = try self.r.int(u32, list);
            if (try self.find(list + 4, count, 6, id)) |rec| return .{ .paint = list +| try self.r.int(u32, rec + 2) };
        }
    }
    const count = try self.r.int(u16, at.num_base_glyphs);
    if (count == 0) return null;
    const rec = try self.find(try self.r.int(u32, at.base_glyphs), count, 6, id) orelse return null;
    return .{ .layers = .{ .first = try self.r.int(u16, rec + 2), .count = try self.r.int(u16, rec + 4) } };
}

/// The record of `size` bytes beginning with glyph `id`, of `count` sorted by it.
fn find(self: ColrTable, first: usize, count: usize, size: usize, id: u16) Reader.Error!?usize {
    var lo: usize = 0;
    var hi = count;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const rec = first +| mid *| size;
        const g = try self.r.int(u16, rec);
        if (g == id) return rec;
        if (g < id) lo = mid + 1 else hi = mid;
    }
    return null;
}

pub const Layer = struct { glyph: GlyphIndex, palette_index: u16 };

/// Version 0's layer record `i`.
pub fn layer(self: ColrTable, i: usize) Error!Layer {
    if (i >= try self.r.int(u16, at.num_layer_records)) return error.PaintInvalid;
    const rec = try self.r.int(u32, at.layer_records) +| 4 * i;
    return .{ .glyph = @fromBackingInt(try self.r.int(u16, rec)), .palette_index = try self.r.int(u16, rec + 2) };
}

pub fn paintAt(self: ColrTable, offset: usize) Error!Paint {
    return paint.read(self.r, offset);
}

/// The offset of paint `i` of the layer list, which `Paint.layers` counts in.
pub fn layerPaint(self: ColrTable, i: usize) Error!usize {
    const list = try self.r.int(u32, at.layer_list);
    if (list == 0 or i >= try self.r.int(u32, list)) return error.PaintInvalid;
    return list +| try self.r.int(u32, list +| 4 +| 4 *| i);
}

/// A box in font units.
pub const ClipBox = struct { x_min: f64, y_min: f64, x_max: f64, y_max: f64 };

/// The box `glyph`'s paint is cut to; null when the font gives none.
pub fn clipBox(self: ColrTable, glyph: GlyphIndex) Reader.Error!?ClipBox {
    if (self.version() < 1) return null;
    const list = try self.r.int(u32, at.clip_list);
    if (list == 0) return null;
    const id = @backingInt(glyph);
    var lo: usize = 0;
    var hi: usize = try self.r.int(u32, list + 1);
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const rec = list +| 5 +| 7 *| mid;
        if (id < try self.r.int(u16, rec)) {
            hi = mid;
        } else if (id > try self.r.int(u16, rec + 2)) {
            lo = mid + 1;
        } else {
            const box = list + try self.r.int(u24, rec + 4);
            return .{
                .x_min = try self.r.fword(box + 1),
                .y_min = try self.r.fword(box + 3),
                .x_max = try self.r.fword(box + 5),
                .y_max = try self.r.fword(box + 7),
            };
        }
    }
    return null;
}

test {
    _ = @import("_test/colr.zig");
}
