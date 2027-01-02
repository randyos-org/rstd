//! A set of glyphs, as bits from the first of them to the last: the glyphs
//! of some coverage tables, which a `Plan` tests each glyph of a string
//! against before it reads a subtable.

const std = @import("std");
const rstd = @import("rstd");
const Coverage = @import("../gpos/Coverage.zig");
const Reader = @import("../Reader.zig");
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;

const Allocator = std.mem.Allocator;
const Glyphs = @This();

first: u16 = 0,
bits: std.bit_set.Dynamic = .{},

pub const Error = Allocator.Error || Reader.Error;

pub fn deinit(self: *Glyphs, gpa: Allocator) void {
    self.bits.deinit(gpa);
}

pub fn has(self: *const Glyphs, glyph: GlyphIndex) bool {
    const g = @backingInt(glyph);
    if (g < self.first) return false;
    const i = g - self.first;
    return i < self.bits.bit_length and self.bits.isSet(i);
}

/// The glyphs of the coverage tables at `offsets` in `t`.
pub fn ofCoverages(gpa: Allocator, t: Reader, offsets: []const usize) Error!Glyphs {
    var lo: u32 = std.math.maxInt(u16);
    var hi: u32 = 0;
    for (offsets) |at| {
        const c = try coverageAt(t, at);
        for (0..count(c)) |i| {
            const r = rangeOf(c, i);
            if (r[1] < r[0]) continue;
            lo = @min(lo, r[0]);
            hi = @max(hi, r[1]);
        }
    }
    if (lo > hi) return .{};
    var bits: std.bit_set.Dynamic = try .initEmpty(gpa, hi - lo + 1);
    for (offsets) |at| {
        const c = try coverageAt(t, at);
        for (0..count(c)) |i| {
            const r = rangeOf(c, i);
            if (r[1] < r[0]) continue;
            bits.setRangeValue(.{ .start = r[0] - lo, .end = r[1] - lo + 1 }, true);
        }
    }
    return .{ .first = @intCast(lo), .bits = bits };
}

fn coverageAt(t: Reader, at: usize) Reader.Error!Coverage {
    if (at > t.data.len) return error.EndOfStream;
    const c: Coverage = .{ .table_data = t.data[at..] };
    if (!c.isWhole()) return error.EndOfStream;
    return c;
}

/// Its glyphs (format 1) or ranges (format 2).
fn count(c: Coverage) usize {
    return switch (c.format()) {
        1 => c.glyphCount(),
        2 => c.rangeCount(),
        else => 0,
    };
}

/// Its glyph or range `i`, the first and the last glyph.
fn rangeOf(c: Coverage, i: usize) [2]u32 {
    if (c.format() == 1) {
        const g = @backingInt(c.getGlyph(i));
        return .{ g, g };
    }
    const r = c.getRangeRecord(i);
    return .{ r.start_glyph_id, r.end_glyph_id };
}
