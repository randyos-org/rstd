//! Tests: glyph advances not rounded to whole pixels, glyphs at quarter
//! pixel phases, and measuring by the same advances (issue N515).

const std = @import("std");
const rstd = @import("rstd");
const font = rstd.rgl.font.cache;
const Style = @import("../Style.zig");
const fonts = @import("fonts.zig");
const calt_font = @import("../../_test/calt_font.zig");

const testing = std.testing;

/// How the editor draws code: smooth, hinted, at the font's own advances.
const exact: font.RasterFlags = .{ .smooth = true, .hinted = true, .whole_pixel_advance = false };

/// Consolas' advance at `size` points: 1126 units of 2048 an em.
fn consolasAdvance(size: f32) f32 {
    return 1126.0 * font.emPixels(size) / 2048.0;
}

test "font cache: advances are the font's own without whole pixels, rounded by default" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);
    const advance = consolasAdvance(9);
    try testing.expect(advance != @round(advance));
    const run = try cache.runFromString(tag, 9, 0, 0, exact, "abc");
    for (run.pieces) |p| try testing.expectApproxEqAbs(advance, p.advance, 1e-4);
    try testing.expectApproxEqAbs(3 * advance, run.dim.x, 1e-4);
    // the default, and the measuring of text drawn with it, stay whole
    const whole = try cache.runFromString(tag, 9, 0, 0, .{ .smooth = true, .hinted = true }, "abc");
    for (whole.pieces) |p| try testing.expectEqual(@round(p.advance), p.advance);
    try testing.expectEqual(@round(advance), try cache.columnSize(tag, 9, .{}));
    try testing.expectApproxEqAbs(advance, try cache.columnSize(tag, 9, exact), 1e-4);
}

test "font cache: glyphs land on whole pixels at the phase nearest their pen" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);
    const advance = consolasAdvance(9);
    for ([_]f32{ 0, 0.3, 7.6 }) |base| {
        const run = try cache.runFromString(tag, 9, base, 0, exact, "nnnnnnnn");
        var pen = base;
        var seen: [Style.phases]bool = @splat(false);
        for (run.pieces) |p| {
            // the draw list puts a piece at its pen in the line plus its offset
            const left = pen + p.offset.x;
            try testing.expectApproxEqAbs(@round(left), left, 1e-3);
            seen[Style.Phase.of(pen).phase] = true;
            pen += advance;
        }
        // 6.6 pixels apart, eight glyphs take more than one phase
        try testing.expect(std.mem.count(bool, &seen, &.{true}) > 1);
    }
    // the same glyph shifted a quarter pixel has pixels of its own
    const a = try cache.runFromString(tag, 9, 0, 0, exact, "n");
    const b = try cache.runFromString(tag, 9, 0.25, 0, exact, "n");
    try testing.expect(!std.meta.eql(a.pieces[0].subrect, b.pieces[0].subrect));
    // a run is kept per pen it starts at: its offset takes the quarter off
    const moved = b.pieces[0].offset.x + 0.25 - a.pieces[0].offset.x;
    try testing.expectApproxEqAbs(@round(moved), moved, 1e-4);
    try testing.expect(b.pieces[0].offset.x != a.pieces[0].offset.x);
}

test "font cache: a phase is the nearest quarter pixel" {
    const cases = [_]struct { x: f32, whole: f32, phase: u8 }{
        .{ .x = 0, .whole = 0, .phase = 0 },
        .{ .x = 0.1, .whole = 0, .phase = 0 },
        .{ .x = 0.2, .whole = 0, .phase = 1 },
        .{ .x = 7.2, .whole = 7, .phase = 1 },
        .{ .x = 14.4, .whole = 14, .phase = 2 },
        .{ .x = 21.6, .whole = 21, .phase = 2 },
        .{ .x = 28.8, .whole = 28, .phase = 3 },
        .{ .x = 35.9, .whole = 36, .phase = 0 },
    };
    for (cases) |c| {
        const at: Style.Phase = .of(c.x);
        try testing.expectEqual(c.whole, at.whole);
        try testing.expectEqual(c.phase, at.phase);
    }
}

test "font cache: what is measured without whole pixels is what is drawn" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);
    const line = "let x = foo(1);\tbar";
    const tab = 4 * try cache.columnSize(tag, 9, exact);
    const drawn = try cache.runFromString(tag, 9, 0, tab, exact, line);
    try testing.expectEqual(drawn.dim.x, (try cache.dimFromString(tag, 9, 0, tab, exact, line)).x);
    var pen: f32 = 0;
    var at: usize = 0;
    for (drawn.pieces) |p| {
        try testing.expectEqual(pen, (try cache.placeOf(tag, 9, 0, tab, exact, line, at)).x);
        try testing.expectEqual(at, try cache.charPosFromX(tag, 9, 0, tab, exact, line, pen + 0.1));
        pen += p.advance;
        at += p.decode_size;
    }
    // the tab reaches a multiple of four columns exactly
    try testing.expectApproxEqAbs(4 * tab, (try cache.placeOf(tag, 9, 0, tab, exact, line, line.len - 3)).x, 1e-3);
    const col = try cache.columnSize(tag, 9, exact);
    const lines = try cache.wrappedLines(arena_state.allocator(), tag, 9, 0, 0, exact, "aaaa bbbb", 6.5 * col);
    try testing.expectEqual(@as(usize, 2), lines.len);
}

test "font cache: a ligature at exact advances spans its characters' advances" {
    const data = try calt_font.build(testing.allocator);
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    try cache.setFeatures(&.{"liga".*});
    // 600 units of 1000 an em at 11 points: 8.8 pixels
    const advance = 600.0 * font.emPixels(11) / 1000.0;
    const flags: font.RasterFlags = .{ .features = true, .whole_pixel_advance = false };
    for ([_]f32{ 0, 0.3, 5.7 }) |base| {
        const run = try cache.runFromString(tag, 11, base, 0, flags, "a->b");
        try testing.expectApproxEqAbs(4 * advance, run.dim.x, 1e-3);
        for (run.pieces) |p| try testing.expectApproxEqAbs(advance, p.advance, 1e-4);
        // the arrow draws at the hyphen, on whole pixels, and the > draws nothing
        const arrow = run.pieces[1];
        try testing.expect(run.pieces[2].texture == null);
        const pen = base + advance;
        const left = pen + arrow.offset.x;
        try testing.expectApproxEqAbs(@round(left), left, 1e-3);
        // its box, 100 units in from both sides of two advances, within its pixels
        const right = left + (arrow.subrect.max.x - arrow.subrect.min.x);
        try testing.expect(left <= pen + advance / 6 and left > pen + advance / 6 - 2);
        try testing.expect(right >= pen + 2 * advance - advance / 6 and right < pen + 2 * advance - advance / 6 + 2);
        // the b after it starts where four exact advances put it
        const b = run.pieces[3];
        const b_left = base + 3 * advance + b.offset.x;
        try testing.expect(b_left <= base + 3 * advance + advance / 6 and b_left > base + 3 * advance + advance / 6 - 2);
    }
}
