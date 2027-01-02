//! Tests: text drawn into buckets and onto rgl's software surface, with
//! fonts from the Windows fonts folder; one test writes a sample to
//! `.zig-cache/tmp/drawlist-text.png` to look at.

const std = @import("std");
const rstd = @import("rstd");
const draw = rstd.rgl.drawlist;
const rgl = rstd.rgl;
const font = rgl.font.cache;
const fonts = @import("../../font/cache/_test/fonts.zig");
const emoji_font = @import("../../font/_test/emoji_font.zig");

const testing = std.testing;
const Bucket = draw.Bucket;
const PointF32 = rgl.geometry.PointF32;
const RGBA = rgl.color.RGBA;
const RGBAf32 = rgl.color.RGBAf32;

const black: RGBA = .{ .r = 0, .g = 0, .b = 0, .a = 255 };
const white: RGBAf32 = .{ .r = 1, .g = 1, .b = 1, .a = 1 };

/// The rectangles of the bucket's UI passes.
fn instances(arena: std.mem.Allocator, bucket: *const Bucket) ![]rgl.rect.Instance {
    var out: std.ArrayList(rgl.rect.Instance) = .empty;
    for (bucket.passes.items.items) |pass| switch (pass) {
        .ui => |ui| for (ui.rects.items) |group| {
            for (group.batches.batches.items) |b| try out.appendSlice(arena, b.items());
        },
        else => {},
    };
    return out.items;
}

test "drawlist: text is a rectangle per visible glyph, in one atlas's group" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);

    var b: Bucket = .empty;
    const p: PointF32 = .{ .x = 3, .y = 20 };
    try b.text(arena, &cache, tag, 11, 0, 0, .{}, p, white, "a b.c");
    const insts = try instances(arena, &b);
    try testing.expectEqual(@as(usize, 4), insts.len);
    try testing.expectEqual(@as(usize, 1), b.passes.items.items[0].ui.rects.items.len);
    const run = try cache.runFromString(tag, 11, 0, 0, .{}, "a b.c");
    try testing.expectEqual(run.pieces[0].subrect, insts[0].src);
    try testing.expectEqual(p.x + run.pieces[0].offset.x, insts[0].dst.min.x);
    try testing.expectEqual(p.y + run.pieces[0].offset.y, insts[0].dst.min.y);
    // "b" is two advances along
    try testing.expectEqual(p.x + 2 * run.pieces[0].advance + run.pieces[2].offset.x, insts[1].dst.min.x);
}

test "drawlist: text on a software surface lights pixels only within its run" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.segoe);

    for ([_]font.RasterFlags{ .{}, .{ .hinted = true } }) |flags| {
        var b: Bucket = .empty;
        const p: PointF32 = .{ .x = 10, .y = 30 };
        const string = "Hello, gl\u{e9}yph!";
        try b.text(arena, &cache, tag, 11, 0, 0, flags, p, white, string);
        var surface = try rgl.Surface.init(arena, 140, 48, .{ .sw = .{ .fill = black } });
        try draw.submit(testing.allocator, &surface, &b);

        const run = try cache.runFromString(tag, 11, 0, 0, flags, string);
        const x0: u32 = @intFromFloat(p.x);
        const x1: u32 = @intFromFloat(p.x + run.dim.x + 1);
        const y0: u32 = @intFromFloat(@floor(p.y - run.ascent - 1));
        const y1: u32 = @intFromFloat(@ceil(p.y + run.descent + 1));
        const target = surface.impl.sw.target;
        var lit: usize = 0;
        for (0..target.height) |y| for (0..target.width) |x| {
            const on = !target.getPixel(@intCast(x), @intCast(y)).equals(black);
            const inside = x >= x0 and x < x1 and y >= y0 and y < y1;
            if (on) {
                try testing.expect(inside);
                lit += 1;
            }
        };
        try testing.expect(lit > 100);
    }
}

test "drawlist: a run list too wide is cut short before its trailer" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);
    const col = try cache.columnSize(tag, 11, .{});

    var list: draw.FStrList = .empty;
    try list.pushNew(arena, .{ .font = tag, .color = white, .size = 11, .underline_thickness = 1 }, .{}, "abcdefghij");
    const runs = try draw.frunsFromFstrs(arena, &cache, null, 0, &list);
    const trailer = try cache.runFromString(tag, 11, 0, 0, .{}, "...");

    // fits: every glyph and the underline
    var whole: Bucket = .empty;
    try whole.truncatedFancyRunList(arena, .zero, &runs, 20 * col, trailer);
    try testing.expectEqual(@as(usize, 11), (try instances(arena, &whole)).len);

    // 6 columns: 3 glyphs, the underline, then the trailer's 3, fading
    var cut: Bucket = .empty;
    try cut.truncatedFancyRunList(arena, .zero, &runs, 6 * col, trailer);
    const insts = try instances(arena, &cut);
    try testing.expectEqual(@as(usize, 7), insts.len);
    try testing.expect(insts[3].omit_texture);
    try testing.expectEqual(@as(f32, 3 * col), insts[3].dst.max.x);
    try testing.expectEqual(@as(f32, 1), insts[4].colors[0].a);
    try testing.expectEqual(@as(f32, 0.25), insts[6].colors[0].a);
    for (insts) |inst| try testing.expect(inst.dst.max.x <= 6 * col + 1);
}

test "drawlist: fuzzy matches are rounded rectangles behind their glyphs, cut at the width" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try fonts.open(&cache, fonts.consolas);
    const col = try cache.columnSize(tag, 11, .{});

    var list: draw.FStrList = .empty;
    try list.pushNew(arena, .{ .font = tag, .color = white, .size = 11 }, .{}, "abcdefghij");
    const runs = try draw.frunsFromFstrs(arena, &cache, null, 0, &list);
    const run = runs.items.items[0].run;
    const ranges = [_]draw.RangeU64{ .of(3, 1), .{ .min = 8, .max = 10 }, .{ .min = 20, .max = 30 } };
    const p: PointF32 = .{ .x = 5, .y = 20 };

    var b: Bucket = .empty;
    try b.truncatedFancyRunFuzzyMatches(arena, p, &runs, 9 * col, &ranges, white);
    const insts = try instances(arena, &b);
    // the range past the text draws nothing
    try testing.expectEqual(@as(usize, 2), insts.len);
    const pad = run.ascent / 4;
    try testing.expectEqual(p.x + col + run.pieces[1].offset.x - pad, insts[0].dst.min.x);
    try testing.expectEqual(p.x + 3 * col + pad, insts[0].dst.max.x);
    try testing.expectEqual((run.descent + run.ascent) / 4, insts[0].corner_radii[0]);
    // the second is cut at 9 columns
    try testing.expectEqual(p.x + 8 * col + run.pieces[8].offset.x - pad, insts[1].dst.min.x);
    try testing.expectEqual(p.x + 9 * col, insts[1].dst.max.x);
}

test "drawlist: a sample of text written to a PNG" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const mono = try fonts.open(&cache, fonts.consolas);
    const sans = try fonts.open(&cache, fonts.segoe);

    var b: Bucket = .empty;
    const lines = [_]struct { tag: font.Tag, size: f32, flags: font.RasterFlags, text: []const u8 }{
        .{ .tag = sans, .size = 11, .flags = .{}, .text = "Segoe UI 11: The quick brown fox jumps over the lazy dog." },
        .{ .tag = sans, .size = 11, .flags = .{ .hinted = true }, .text = "Hinted: The quick brown fox jumps over the lazy dog." },
        .{ .tag = mono, .size = 11, .flags = .{}, .text = "Consolas 11: fn main() !void { x[i] = 0x7f; } // caf\u{e9}" },
        .{ .tag = mono, .size = 11, .flags = .{ .hinted = true }, .text = "Hinted:\tfn main() !void { x[i] = 0x7f; }" },
        .{ .tag = sans, .size = 20, .flags = .{}, .text = "Segoe UI 20: Sphinx of black quartz" },
        .{ .tag = mono, .size = 20, .flags = .{ .hinted = true }, .text = "Consolas 20: {}[]()<>|@#$%&*" },
    };
    var y: f32 = 4;
    for (lines) |l| {
        const m = cache.metrics(l.tag, l.size);
        y += @ceil(m.ascent);
        try b.text(arena, &cache, l.tag, l.size, 0, 4 * try cache.columnSize(l.tag, l.size, .{}), l.flags, .{ .x = 6, .y = y }, white, l.text);
        y += @ceil(m.descent + m.line_gap);
    }
    var surface = try rgl.Surface.init(arena, 520, @intFromFloat(y + 4), .{ .sw = .{ .fill = .{ .r = 30, .g = 30, .b = 36, .a = 255 } } });
    try draw.submit(testing.allocator, &surface, &b);

    const png = try rgl.codecs.png.encode(arena, &surface.impl.sw.target);
    const dir = std.Io.Dir.cwd();
    try dir.createDirPath(testing.io, ".zig-cache/tmp");
    try dir.writeFile(testing.io, .{ .sub_path = ".zig-cache/tmp/drawlist-text.png", .data = png });
}

test "drawlist: a glyph in colors keeps them whatever the text's color, and takes its alpha" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const data = try emoji_font.build(testing.allocator);
    defer testing.allocator.free(data);
    const tag = try cache.tagFromData(data);

    var b: Bucket = .empty;
    const p: PointF32 = .{ .x = 4, .y = 40 };
    const green: RGBAf32 = .{ .r = 0, .g = 1, .b = 0, .a = 1 };
    // a man, drawn in red, then a check mark, drawn in the text's color
    try b.text(arena, &cache, tag, 24, 0, 0, .{}, p, green, "\u{1F468}\u{2714}");
    var surface = try rgl.Surface.init(arena, 100, 48, .{ .sw = .{ .fill = black } });
    try draw.submit(testing.allocator, &surface, &b);
    const run = try cache.runFromString(tag, 24, 0, 0, .{}, "\u{1F468}\u{2714}");
    try testing.expect(run.pieces[0].colored and !run.pieces[1].colored);
    const target = surface.impl.sw.target;
    const second: u32 = @intFromFloat(p.x + run.pieces[0].advance);
    try testing.expectEqual(RGBA{ .r = 255, .g = 0, .b = 0, .a = 255 }, target.getPixel(12, 30));
    try testing.expectEqual(RGBA{ .r = 0, .g = 255, .b = 0, .a = 255 }, target.getPixel(second + 8, 30));

    var faint: Bucket = .empty;
    try faint.text(arena, &cache, tag, 24, 0, 0, .{}, p, .{ .r = 0, .g = 1, .b = 0, .a = 0.25 }, "\u{1F468}");
    const insts = try instances(arena, &faint);
    try testing.expectEqual(RGBAf32{ .r = 1, .g = 1, .b = 1, .a = 0.25 }, insts[0].colors[0]);
}

test "drawlist: lines and blocks of the cells of a grid meet, with no font for them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    for ([_]f32{ 13, 20 }) |h| {
        var b: Bucket = .empty;
        for (0..3) |row| for ([_]u21{ 0x2502, 0x2588 }, 0..) |c, column| {
            const at: rgl.geometry.PointF32 = .{ .x = @as(f32, @floatFromInt(column)) * 9, .y = @as(f32, @floatFromInt(row)) * h };
            try testing.expect(try b.cellGlyph(arena, &cache, c, .fromPosSize(at, .{ .x = 9, .y = h }), white));
        };
        try testing.expect(!try b.cellGlyph(arena, &cache, 'a', .{ .max = .{ .x = 9, .y = 9 } }, white));
        var surface = try rgl.Surface.init(arena, 18, @intFromFloat(h * 3), .{ .sw = .{ .fill = black } });
        try draw.submit(testing.allocator, &surface, &b);
        const target = surface.impl.sw.target;
        for (0..target.height) |y| for (0..18) |x| {
            const want: u8 = if (x == 4 or x >= 9) 255 else 0;
            try testing.expectEqual(want, target.getPixel(@intCast(x), @intCast(y)).g);
        };
    }
    try testing.expectEqual(@as(usize, 4), cache.cell_glyphs.count());
}
