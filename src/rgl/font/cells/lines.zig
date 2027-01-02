//! Box drawing, U+2500 to U+257F. A character is up to four arms, each from
//! the middle of an edge of the cell to its center, light, heavy or double;
//! all have their lines at the same places across the edge, so they meet
//! those of the next cell. Besides them there are dashed lines, rounded
//! corners and diagonals.

const std = @import("std");
const rstd = @import("rstd");
const Coverage = @import("../../image.zig").Image(u8);
const cells = rstd.rgl.font.cells;
const shape = @import("shape.zig");

const Weight = enum { none, light, heavy, double };

/// The arms of U+2500 to U+257F, each character's left, right, up and down;
/// checked against their Unicode names. Blank ones are drawn otherwise.
pub const arms = [128]*const [4]u8{
    "ll..", "hh..", "..ll", "..hh", "    ", "    ", "    ", "    ", "    ", "    ", "    ", "    ", ".l.l", ".h.l", ".l.h", ".h.h",
    "l..l", "h..l", "l..h", "h..h", ".ll.", ".hl.", ".lh.", ".hh.", "l.l.", "h.l.", "l.h.", "h.h.", ".lll", ".hll", ".lhl", ".llh",
    ".lhh", ".hhl", ".hlh", ".hhh", "l.ll", "h.ll", "l.hl", "l.lh", "l.hh", "h.hl", "h.lh", "h.hh", "ll.l", "hl.l", "lh.l", "hh.l",
    "ll.h", "hl.h", "lh.h", "hh.h", "lll.", "hll.", "lhl.", "hhl.", "llh.", "hlh.", "lhh.", "hhh.", "llll", "hlll", "lhll", "hhll",
    "llhl", "lllh", "llhh", "hlhl", "lhhl", "hllh", "lhlh", "hhhl", "hhlh", "hlhh", "lhhh", "hhhh", "    ", "    ", "    ", "    ",
    "dd..", "..dd", ".d.l", ".l.d", ".d.d", "d..l", "l..d", "d..d", ".dl.", ".ld.", ".dd.", "d.l.", "l.d.", "d.d.", ".dll", ".ldd",
    ".ddd", "d.ll", "l.dd", "d.dd", "dd.l", "ll.d", "dd.d", "ddl.", "lld.", "ddd.", "ddll", "lldd", "dddd", "    ", "    ", "    ",
    "    ", "    ", "    ", "    ", "l...", "..l.", ".l..", "...l", "h...", "..h.", ".h..", "...h", "lh..", "..lh", "hl..", "..hl",
};

pub fn draw(cell: Coverage, codepoint: u21) void {
    const line: i64 = cells.lineWidth(cell.width);
    switch (codepoint) {
        0x2504, 0x2505 => dashes(cell, line, .across, codepoint == 0x2505, 3),
        0x2506, 0x2507 => dashes(cell, line, .down, codepoint == 0x2507, 3),
        0x2508, 0x2509 => dashes(cell, line, .across, codepoint == 0x2509, 4),
        0x250A, 0x250B => dashes(cell, line, .down, codepoint == 0x250B, 4),
        0x254C, 0x254D => dashes(cell, line, .across, codepoint == 0x254D, 2),
        0x254E, 0x254F => dashes(cell, line, .down, codepoint == 0x254F, 2),
        0x256D => arc(cell, line, 1, 1),
        0x256E => arc(cell, line, -1, 1),
        0x256F => arc(cell, line, -1, -1),
        0x2570 => arc(cell, line, 1, -1),
        0x2571...0x2573 => {
            const w: f32 = @floatFromInt(cell.width);
            const h: f32 = @floatFromInt(cell.height);
            const half = @as(f32, @floatFromInt(line)) / 2;
            if (codepoint != 0x2572) shape.add(cell, shape.Stroke{ .x0 = 0, .y0 = h, .x1 = w, .y1 = 0, .half = half });
            if (codepoint != 0x2571) shape.add(cell, shape.Stroke{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h, .half = half });
        },
        0x2500...0x2503, 0x250C...0x254B, 0x2550...0x256C, 0x2574...0x257F => {
            const a = arms[codepoint - 0x2500];
            const left = weightOf(a[0]);
            const right = weightOf(a[1]);
            const up = weightOf(a[2]);
            const down = weightOf(a[3]);
            arm(cell, line, .across, .start, left, right, up, down);
            arm(cell, line, .across, .end, right, left, up, down);
            arm(cell, line, .down, .start, up, down, left, right);
            arm(cell, line, .down, .end, down, up, left, right);
        },
        else => {},
    }
}

fn weightOf(c: u8) Weight {
    return switch (c) {
        'l' => .light,
        'h' => .heavy,
        'd' => .double,
        else => .none,
    };
}

const Axis = enum {
    across,
    down,

    fn length(self: Axis, cell: Coverage) i64 {
        return switch (self) {
            .across => cell.width,
            .down => cell.height,
        };
    }

    fn other(self: Axis) Axis {
        return switch (self) {
            .across => .down,
            .down => .across,
        };
    }

    /// Fills from `a0` to `a1` along the axis, where `band` is across it.
    fn put(self: Axis, cell: Coverage, a0: i64, a1: i64, band: Band) void {
        switch (self) {
            .across => shape.fill(cell, a0, band.from, a1, band.to, 255),
            .down => shape.fill(cell, band.from, a0, band.to, a1, 255),
        }
    }
};

const Band = struct { from: i64, to: i64 };

/// Where a line is across an edge `length` long; of a double one, its two
/// lines with the gap between them, each `line` thick.
fn bandOf(length: i64, line: i64, weight: Weight) Band {
    const from = @divFloor(length - line, 2);
    return switch (weight) {
        .none => .{ .from = @divFloor(length, 2), .to = @divFloor(length, 2) },
        .light => .{ .from = from, .to = from + line },
        .heavy => .{ .from = @divFloor(length - 2 * line, 2), .to = @divFloor(length - 2 * line, 2) + 2 * line },
        .double => .{ .from = from - line, .to = from + 2 * line },
    };
}

/// An arm of `weight` from an edge inward, where `opposite` is the arm it
/// would go on as, and `before` and `after` are those on its two sides, the
/// one nearer the cell's top left first.
fn arm(cell: Coverage, line: i64, axis: Axis, side: enum { start, end }, weight: Weight, opposite: Weight, before: Weight, after: Weight) void {
    if (weight == .none) return;
    const length = axis.length(cell);
    const crossing = bandOf(length, line, wider(before, after));
    const place = bandOf(axis.other().length(cell), line, weight);
    if (weight != .double) {
        // to the nearer line of a double one that goes on past it, else to the farther
        const near = (before == .double and after == .double) and opposite == .none;
        const to = if (opposite != .none and (before == .double or after == .double))
            @divFloor(length, 2)
        else switch (side) {
            .start => if (near) crossing.from + line else crossing.to,
            .end => if (near) crossing.to - line else crossing.from,
        };
        return span(cell, axis, side, to, length, place);
    }
    // each of the two lines turns into the arm on its side, or goes round the corner
    for ([2]Weight{ before, after }, [2]Band{
        .{ .from = place.from, .to = place.from + line },
        .{ .from = place.to - line, .to = place.to },
    }) |turn, one| {
        const near = turn == .double;
        span(cell, axis, side, switch (side) {
            .start => if (near) crossing.from + line else crossing.to,
            .end => if (near) crossing.to - line else crossing.from,
        }, length, one);
    }
}

fn span(cell: Coverage, axis: Axis, side: anytype, to: i64, length: i64, band: Band) void {
    switch (side) {
        .start => axis.put(cell, 0, to, band),
        .end => axis.put(cell, to, length, band),
    }
}

fn wider(a: Weight, b: Weight) Weight {
    return if (@backingInt(a) > @backingInt(b)) a else b;
}

/// `count` dashes, each with its gap after it, so that they go on evenly in the next cell.
fn dashes(cell: Coverage, line: i64, axis: Axis, heavy: bool, count: i64) void {
    const length = axis.length(cell);
    const gap = @max(1, @divFloor(length, count * 3));
    const band = bandOf(axis.other().length(cell), line, if (heavy) .heavy else .light);
    var i: i64 = 0;
    while (i < count) : (i += 1) axis.put(cell, @divFloor(i * length, count), @divFloor((i + 1) * length, count) - gap, band);
}

/// A rounded corner of light lines to the edges `right` and `down` say, 1 or -1 each.
fn arc(cell: Coverage, line: i64, right: f32, down: f32) void {
    const across = bandOf(cell.width, line, .light);
    const along = bandOf(cell.height, line, .light);
    const w: f32 = @floatFromInt(cell.width);
    const h: f32 = @floatFromInt(cell.height);
    const half = @as(f32, @floatFromInt(line)) / 2;
    const x = @as(f32, @floatFromInt(across.from)) + half;
    const y = @as(f32, @floatFromInt(along.from)) + half;
    // straight in the last pixel, to meet the line of the next cell
    shape.add(cell, Rounded{ .x = x, .y = y, .right = right, .down = down, .half = half, .radius = @max(0, @min(@min(x, w - x), @min(y, h - y)) - 1) });
}

const Rounded = struct {
    x: f32,
    y: f32,
    right: f32,
    down: f32,
    half: f32,
    radius: f32,

    pub fn inside(self: Rounded, px: f32, py: f32) bool {
        const u = (px - self.x) * self.right;
        const v = (py - self.y) * self.down;
        const r = self.radius;
        if (u >= r and v >= r) return false;
        if (u >= r) return @abs(v) <= self.half;
        if (v >= r) return @abs(u) <= self.half;
        return @abs(@sqrt((r - u) * (r - u) + (r - v) * (r - v)) - r) <= self.half;
    }
};
