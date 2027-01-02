//! The `glyf` and `loca` tables: simple glyphs, their flags and coordinates
//! packed as svg2ttf packs them (fontello/svg2ttf `lib/ttf/tables/glyf.js`,
//! MIT, Copyright (C) 2013-2015 by Vitaly Puzrin), without instructions.

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;
const Point = types.Point;
const Box = types.Box;

const on_curve: u8 = 0x01;
const x_short: u8 = 0x02;
const y_short: u8 = 0x04;
const repeat: u8 = 0x08;
const x_same_or_positive: u8 = 0x10;
const y_same_or_positive: u8 = 0x20;

pub const Tables = struct {
    glyf: List = .empty,
    loca: List = .empty,
    boxes: []Box,
    max_points: u16 = 0,
    max_contours: u16 = 0,

    pub fn deinit(self: *Tables, gpa: Allocator) void {
        self.glyf.deinit(gpa);
        self.loca.deinit(gpa);
        gpa.free(self.boxes);
    }
};

/// `glyf`, and `loca` in the long format, of `glyphs`.
pub fn build(gpa: Allocator, glyphs: []const types.Glyph) types.Error!Tables {
    var t: Tables = .{ .boxes = try gpa.alloc(Box, glyphs.len) };
    errdefer t.deinit(gpa);
    for (glyphs, t.boxes) |g, *box| {
        try bytes.appendIntBE(gpa, &t.loca, u32, t.glyf.items.len);
        box.* = boxOf(g.contours);
        if (g.contours.len == 0) continue;
        if (g.contours.len > std.math.maxInt(i16)) return error.TooManyContours;
        var points: usize = 0;
        for (g.contours) |c| points += c.len;
        if (points > std.math.maxInt(u16)) return error.TooManyPoints;
        t.max_points = @max(t.max_points, @as(u16, @intCast(points)));
        t.max_contours = @max(t.max_contours, @as(u16, @intCast(g.contours.len)));
        try encode(gpa, &t.glyf, g.contours, box.*);
        if (t.glyf.items.len > std.math.maxInt(u32)) return error.TableTooLarge;
    }
    try bytes.appendIntBE(gpa, &t.loca, u32, t.glyf.items.len);
    return t;
}

/// The box of the contours' points, on and off the curve, as `glyf` states it.
pub fn boxOf(contours: []const []const Point) Box {
    var box: ?Box = null;
    for (contours) |c| for (c) |p| {
        if (box) |*b| {
            b.x_min = @min(b.x_min, p.x);
            b.y_min = @min(b.y_min, p.y);
            b.x_max = @max(b.x_max, p.x);
            b.y_max = @max(b.y_max, p.y);
        } else box = .{ .x_min = p.x, .y_min = p.y, .x_max = p.x, .y_max = p.y };
    };
    return box orelse .{};
}

fn encode(gpa: Allocator, out: *List, contours: []const []const Point, box: Box) types.Error!void {
    try bytes.appendIntBE(gpa, out, i16, contours.len);
    try bytes.appendIntBE(gpa, out, i16, box.x_min);
    try bytes.appendIntBE(gpa, out, i16, box.y_min);
    try bytes.appendIntBE(gpa, out, i16, box.x_max);
    try bytes.appendIntBE(gpa, out, i16, box.y_max);
    var end: usize = 0;
    for (contours) |c| {
        end += c.len;
        try bytes.appendIntBE(gpa, out, u16, end - 1);
    }
    try bytes.appendIntBE(gpa, out, u16, 0); // instructionLength

    var flags: List = .empty;
    defer flags.deinit(gpa);
    var xs: List = .empty;
    defer xs.deinit(gpa);
    var ys: List = .empty;
    defer ys.deinit(gpa);
    var prev_x: i32 = 0;
    var prev_y: i32 = 0;
    for (contours) |c| for (c) |p| {
        const dx = std.math.cast(i16, @as(i32, p.x) - prev_x) orelse return error.CoordinateOutOfRange;
        const dy = std.math.cast(i16, @as(i32, p.y) - prev_y) orelse return error.CoordinateOutOfRange;
        prev_x = p.x;
        prev_y = p.y;
        var flag: u8 = if (p.on_curve) on_curve else 0;
        flag |= try delta(gpa, &xs, dx, x_short, x_same_or_positive);
        flag |= try delta(gpa, &ys, dy, y_short, y_same_or_positive);
        try flags.append(gpa, flag);
    };
    try packFlags(gpa, out, flags.items);
    try out.appendSlice(gpa, xs.items);
    try out.appendSlice(gpa, ys.items);
    while (out.items.len % 4 != 0) try out.append(gpa, 0);
}

/// Appends a coordinate's delta to `list`, returning its flag bits.
fn delta(gpa: Allocator, list: *List, d: i16, short: u8, same_or_positive: u8) Allocator.Error!u8 {
    if (d == 0) return same_or_positive;
    if (d >= -0xFF and d <= 0xFF) {
        try list.append(gpa, @intCast(@abs(d)));
        return short | (if (d > 0) same_or_positive else 0);
    }
    try bytes.appendIntBE(gpa, list, i16, d);
    return 0;
}

/// Runs of one flag as the flag with its repeat bit and a count.
fn packFlags(gpa: Allocator, out: *List, flags: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (i < flags.len) {
        var n: usize = 1;
        while (i + n < flags.len and flags[i + n] == flags[i] and n < 256) n += 1;
        if (n > 1) {
            try out.append(gpa, flags[i] | repeat);
            try out.append(gpa, @intCast(n - 1));
        } else try out.append(gpa, flags[i]);
        i += n;
    }
}
