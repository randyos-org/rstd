//! Walks a glyph's paints and draws them onto a canvas of sRGB-encoded
//! colors with premultiplied alpha.

const std = @import("std");
const rstd = @import("rstd");
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const types = rstd.rgl.font.sfnt.types;
const paint = @import("../../sfnt/tables/colr/paint.zig");
const ColrTable = @import("../../sfnt/tables/colr/ColrTable.zig");
const CpalTable = @import("../../sfnt/tables/cpal.zig").CpalTable;
const Affine = @import("../../outline/transform.zig").Affine;
const color = rstd.rgl.color;
const composite = rstd.rgl.font.render.color.composite;
const Gradient = rstd.rgl.font.render.color.Gradient;
const Mask = @import("Mask.zig");

const Allocator = std.mem.Allocator;
const GlyphIndex = types.GlyphIndex;
const RGBA = color.RGBA;
const V4 = composite.V4;
const V2 = @Vector(2, f64);

const Painter = @This();

/// Dropped by the caller when the glyph is done.
arena: Allocator,
sfnt: *const Sfnt,
colr: ColrTable,
cpal: CpalTable,
/// Drawn for the palette's "text color".
foreground: RGBA,
/// The canvas's size, and its top left pixel, with y down.
width: u32,
height: u32,
x0: i32,
y0: i32,
/// How many more paints may be drawn: a graph can name one many times.
left: u32 = max_paints,

pub const Error = ColrTable.Error || Mask.Error;

/// Noto Color Emoji's largest glyph has under a thousand.
const max_paints = 1 << 14;
/// Paints within paints; also what ends a loop of them.
const max_depth = 64;

pub fn canvas(self: *const Painter) Allocator.Error![]V4 {
    const px = try self.arena.alloc(V4, @as(usize, self.width) * self.height);
    @memset(px, @splat(0));
    return px;
}

/// What fills an outline, or everything.
const Fill = union(enum) {
    solid: V4,
    /// With the way from a pixel's center back to the gradient's space.
    gradient: struct { g: Gradient, back: Affine },

    fn at(self: Fill, x: f64, y: f64) V4 {
        return switch (self) {
            .solid => |c| c,
            .gradient => |f| f.g.at(f.back.apply(.{ x, y })),
        };
    }
};

/// Draws `root` on `dst`, `m` taking font units to pixels.
pub fn drawRoot(self: *Painter, root: ColrTable.Root, m: Affine, dst: []V4) Error!void {
    return self.drawRootAt(root, m, dst, 0);
}

fn drawRootAt(self: *Painter, root: ColrTable.Root, m: Affine, dst: []V4, depth: u32) Error!void {
    switch (root) {
        .paint => |p| try self.draw(p, m, dst, depth),
        .layers => |l| for (0..l.count) |i| {
            const layer = try self.colr.layer(@as(usize, l.first) + i);
            const mask = try self.maskOf(layer.glyph, m) orelse continue;
            const fill: Fill = .{ .solid = self.solid(.{ .palette_index = layer.palette_index, .alpha = 1 }) };
            self.fillMask(dst, mask, fill);
        },
    }
}

/// The paint at `offset`, on `dst`.
fn draw(self: *Painter, offset: usize, m: Affine, dst: []V4, depth: u32) Error!void {
    if (depth > max_depth or self.left == 0) return error.PaintInvalid;
    self.left -= 1;
    switch (try self.colr.paintAt(offset)) {
        .layers => |l| for (0..l.count) |i| {
            try self.draw(try self.colr.layerPaint(@as(usize, l.first) + i), m, dst, depth + 1);
        },
        .glyph => |g| {
            const mask = try self.maskOf(g.glyph, m) orelse return;
            if (try self.fillOf(g.paint, m)) |fill| return self.fillMask(dst, mask, fill orelse return);
            const inner = try self.canvas();
            try self.draw(g.paint, m, inner, depth + 1);
            for (0..mask.height) |j| for (0..mask.width) |i| {
                const at = self.pixel(mask, i, j) orelse continue;
                dst[at] = composite.over(inner[at] * coverage(mask, i, j), dst[at]);
            };
        },
        .colr_glyph => |g| {
            const root = try self.colr.root(g) orelse return;
            try self.drawRootAt(root, m, dst, depth + 1);
        },
        .transform => |t| try self.draw(t.paint, m.after(t.m), dst, depth + 1),
        .composite => |c| {
            const backdrop = try self.canvas();
            const source = try self.canvas();
            try self.draw(c.backdrop, m, backdrop, depth + 1);
            try self.draw(c.source, m, source, depth + 1);
            for (dst, source, backdrop) |*d, s, b| d.* = composite.over(composite.blend(c.mode, s, b), d.*);
        },
        .solid, .linear, .radial, .sweep => {
            const fill = (try self.fillOf(offset, m) orelse return) orelse return;
            for (dst, 0..) |*d, i| {
                const x = @as(f64, @floatFromInt(self.x0)) + @as(f64, @floatFromInt(i % self.width)) + 0.5;
                const y = @as(f64, @floatFromInt(self.y0)) + @as(f64, @floatFromInt(i / self.width)) + 0.5;
                d.* = composite.over(fill.at(x, y), d.*);
            }
        },
    }
}

/// The fill that the paint at `offset` is, transforms above it included;
/// null when it is something else, and a null within for one that draws nothing.
fn fillOf(self: *Painter, offset: usize, m_in: Affine) Error!??Fill {
    var at = offset;
    var m = m_in;
    for (0..max_depth) |_| {
        const line, const shape = switch (try self.colr.paintAt(at)) {
            .transform => |t| {
                at = t.paint;
                m = m.after(t.m);
                continue;
            },
            .solid => |c| return @as(?Fill, .{ .solid = self.solid(c) }),
            .linear => |g| .{ g.line, Gradient.linear(g.p0, g.p1, g.p2) orelse return @as(?Fill, null) },
            .radial => |g| .{ g.line, Gradient.Shape{ .radial = .{ .c0 = g.c0, .r0 = g.r0, .dc = g.c1 - g.c0, .dr = g.r1 - g.r0 } } },
            .sweep => |g| .{ g.line, Gradient.Shape{ .sweep = .{ .center = g.center, .start = g.start, .span = g.end - g.start } } },
            .layers, .glyph, .colr_glyph, .composite => return null,
        };
        const back = m.inverse() orelse return @as(?Fill, null);
        const gradient: Gradient = .{ .stops = try self.stopsOf(line), .extend = line.extend, .shape = shape };
        if (!gradient.draws()) return @as(?Fill, null);
        return @as(?Fill, .{ .gradient = .{ .g = gradient, .back = back } });
    }
    return error.PaintInvalid;
}

fn stopsOf(self: *Painter, line: paint.ColorLine) Error![]const Gradient.Stop {
    const stops = try self.arena.alloc(Gradient.Stop, line.count);
    for (stops, 0..) |*s, i| {
        const st = try line.stop(i);
        const c, const a = self.colorOf(st.color);
        const l = color.srgb8;
        s.* = .{ .offset = st.offset, .color = .{ l.decode(c.r) * a, l.decode(c.g) * a, l.decode(c.b) * a, a } };
    }
    Gradient.sort(stops);
    return stops;
}

fn solid(self: *const Painter, c: paint.Color) V4 {
    const v, const a = self.colorOf(c);
    const k = a / 255;
    return .{ @as(f32, @floatFromInt(v.r)) * k, @as(f32, @floatFromInt(v.g)) * k, @as(f32, @floatFromInt(v.b)) * k, a };
}

/// The color, and its alpha with the paint's.
fn colorOf(self: *const Painter, c: paint.Color) struct { RGBA, f32 } {
    const v = if (c.palette_index == paint.Color.foreground) self.foreground else self.cpal.color(0, c.palette_index) orelse RGBA.blank;
    const a = std.math.clamp(@as(f64, @floatFromInt(v.a)) / 255 * c.alpha, 0, 1);
    return .{ v, @floatCast(a) };
}

fn maskOf(self: *Painter, glyph: GlyphIndex, m: Affine) Error!?Mask {
    return Mask.of(self.arena, self.sfnt.*, glyph, m);
}

fn fillMask(self: *const Painter, dst: []V4, mask: Mask, fill: Fill) void {
    for (0..mask.height) |j| for (0..mask.width) |i| {
        const at = self.pixel(mask, i, j) orelse continue;
        const cov = coverage(mask, i, j);
        if (cov[0] == 0) continue;
        const x = @as(f64, @floatFromInt(mask.x0)) + @as(f64, @floatFromInt(i)) + 0.5;
        const y = @as(f64, @floatFromInt(mask.y0)) + @as(f64, @floatFromInt(j)) + 0.5;
        dst[at] = composite.over(fill.at(x, y) * cov, dst[at]);
    };
}

fn coverage(mask: Mask, i: usize, j: usize) V4 {
    return @splat(@as(f32, @floatFromInt(mask.data[j * mask.width + i])) / 255);
}

/// Where the mask's pixel is on the canvas; null when it is off it.
fn pixel(self: *const Painter, mask: Mask, i: usize, j: usize) ?usize {
    const x = @as(i64, mask.x0) + @as(i64, @intCast(i)) - self.x0;
    const y = @as(i64, mask.y0) + @as(i64, @intCast(j)) - self.y0;
    if (x < 0 or y < 0 or x >= self.width or y >= self.height) return null;
    return @as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x));
}
