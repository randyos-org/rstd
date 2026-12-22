//! Coverage sampled on each pixel row's center line, with the nonzero
//! winding rule: exact across (`horizontal`, as GDI's and DirectWrite's GDI
//! modes antialias, without their 6x quantization), or each pixel's center
//! alone (`aliased`, as DirectWrite's `DWRITE_RENDERING_MODE_ALIASED`).
//! Thin parts between centers are kept by the TrueType scan converter's
//! dropout rule (OpenType specification, "Instructing TrueType glyphs",
//! the scan converter's rule 3): a part between two adjacent centers that
//! lights neither turns on the one nearer its middle.

const std = @import("std");
const sweep = @import("sweep.zig");

const Allocator = std.mem.Allocator;
const Coverage = @import("../../image.zig").Image(u8);
const Edge = sweep.Edge;

pub const Mode = enum { horizontal, aliased };

/// Columns sampled per pixel for dropouts across the rows in `horizontal`
/// mode, as ClearType oversamples 6 to 1 (microsoft/terminal
/// `src/renderer/atlas/dwrite_helpers.hlsl`, `DWrite_ClearTypeBlend`).
const columns_per_pixel = 6;

const Crossing = struct {
    at: f32,
    winding: i32,

    fn lessThan(_: void, a: Crossing, b: Crossing) bool {
        return a.at < b.at;
    }
};

const Span = struct { a: f32, b: f32 };

/// Fills `result`, whose top left pixel is at (`off_x`, `off_y`), from
/// `edges` in the same space, each top to bottom (`Edge.invert` its
/// original direction).
pub fn fill(gpa: Allocator, result: Coverage, edges: []const Edge, off_x: i32, off_y: i32, mode: Mode) Allocator.Error!void {
    var crossings: std.ArrayList(Crossing) = .empty;
    defer crossings.deinit(gpa);
    var spans: std.ArrayList(Span) = .empty;
    defer spans.deinit(gpa);
    @memset(result.data, 0);
    const left: f32 = @floatFromInt(off_x);
    const top: f32 = @floatFromInt(off_y);
    for (0..result.height) |row| {
        const y = top + @as(f32, @floatFromInt(row)) + 0.5;
        try inside(gpa, &crossings, &spans, edges, .row, y);
        const line = result.data[row * result.width ..][0..result.width];
        for (spans.items) |s| cover(line, s.a - left, s.b - left, mode);
        if (mode == .aliased) for (spans.items) |s| {
            _ = dropout(line, 255, s.a - left, s.b - left);
        };
    }
    // the columns, for parts between row centers
    const n: usize = if (mode == .horizontal) columns_per_pixel else 1;
    const step = 1 / @as(f32, @floatFromInt(n));
    const column = try gpa.alloc(u8, result.height);
    defer gpa.free(column);
    for (0..result.width * n) |c| {
        const x = left + (@as(f32, @floatFromInt(c)) + 0.5) * step;
        try inside(gpa, &crossings, &spans, edges, .column, x);
        @memset(column, 0);
        for (spans.items) |s| cover(column, s.a - top, s.b - top, .aliased);
        const lit: u8 = if (mode == .horizontal) @intFromFloat(@round(255 * step)) else 255;
        for (spans.items) |s| {
            const r = dropout(column, lit, s.a - top, s.b - top) orelse continue;
            const p = &result.data[r * result.width + c / n];
            p.* = @min(255, @as(u16, p.*) + lit);
        }
    }
}

const Axis = enum { row, column };

/// The parts of the line `axis` = `at` inside the outline, in order.
fn inside(gpa: Allocator, crossings: *std.ArrayList(Crossing), spans: *std.ArrayList(Span), edges: []const Edge, axis: Axis, at: f32) Allocator.Error!void {
    crossings.clearRetainingCapacity();
    spans.clearRetainingCapacity();
    for (edges) |e| {
        const dir: i32 = if (e.invert) 1 else -1;
        switch (axis) {
            .row => {
                if (!(e.y0 <= at and at < e.y1)) continue;
                const t = (at - e.y0) / (e.y1 - e.y0);
                try crossings.append(gpa, .{ .at = e.x0 + t * (e.x1 - e.x0), .winding = dir });
            },
            .column => {
                const lo = @min(e.x0, e.x1);
                const hi = @max(e.x0, e.x1);
                if (!(lo <= at and at < hi)) continue;
                const t = (at - e.x0) / (e.x1 - e.x0);
                try crossings.append(gpa, .{ .at = e.y0 + t * (e.y1 - e.y0), .winding = if (e.x1 > e.x0) dir else -dir });
            },
        }
    }
    std.mem.sortUnstable(Crossing, crossings.items, {}, Crossing.lessThan);
    var winding: i32 = 0;
    for (crossings.items, 0..) |c, i| {
        const was = winding;
        winding += c.winding;
        if (was == 0 and winding != 0) try spans.append(gpa, .{ .a = c.at, .b = c.at });
        if ((winding == 0 and was != 0) or (winding != 0 and i + 1 == crossings.items.len)) spans.items[spans.items.len - 1].b = c.at;
    }
}

/// Adds the span from `a` to `b`, in pixels from `line`'s start, to its
/// coverage: the part of each pixel it covers, or whether it covers the
/// pixel's center.
fn cover(line: []u8, a: f32, b: f32, mode: Mode) void {
    const w: f32 = @floatFromInt(line.len);
    const x0 = std.math.clamp(a, 0, w);
    const x1 = std.math.clamp(b, 0, w);
    if (x1 <= x0) return;
    var px: usize = @intFromFloat(@floor(x0));
    while (px < line.len and @as(f32, @floatFromInt(px)) < x1) : (px += 1) {
        const p: f32 = @floatFromInt(px);
        const add: f32 = switch (mode) {
            .horizontal => @min(x1, p + 1) - @max(x0, p),
            .aliased => if (x0 <= p + 0.5 and p + 0.5 < x1) 1 else 0,
        };
        const v = @as(f32, @floatFromInt(line[px])) + add * 255;
        line[px] = @intFromFloat(@min(255, @round(v)));
    }
}

/// The pixel the dropout rule turns on for the span from `a` to `b` when it
/// holds no pixel center and neither center beside it is on, set to `lit`
/// in `line` when the span is a row's; null when the rule turns none on.
fn dropout(line: []u8, lit: u8, a: f32, b: f32) ?usize {
    const first = @ceil(a - 0.5);
    if (first + 0.5 < b) return null;
    const lo = first - 1;
    const mid = (a + b) / 2;
    const near = if (mid - (lo + 0.5) <= first + 0.5 - mid) lo else first;
    const len: f32 = @floatFromInt(line.len);
    const on = struct {
        fn f(l: []const u8, i: f32) bool {
            return i >= 0 and i < @as(f32, @floatFromInt(l.len)) and l[@intFromFloat(i)] == 255;
        }
    }.f;
    if (on(line, lo) or on(line, first)) return null;
    const i = std.math.clamp(near, 0, len - 1);
    const px: usize = @intFromFloat(i);
    line[px] = @max(line[px], lit);
    return px;
}
