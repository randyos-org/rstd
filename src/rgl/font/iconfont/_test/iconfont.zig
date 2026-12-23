//! Tests: icon fonts made from a list, from a TrueType font, an SVG file
//! and a CFF font, read back; their license lists; what is refused.

const std = @import("std");
const iconfont = @import("../__root__.zig");
const write = @import("../../sfnt/write/__root__.zig");
const Sfnt = @import("../../sfnt/Sfnt.zig");
const outline = @import("../../outline/__root__.zig");
const test_fonts = @import("rstd_test_fonts");

const testing = std.testing;

const Files = struct {
    map: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn read(ctx: *anyopaque, arena: std.mem.Allocator, path: []const u8) iconfont.LoadError![]const u8 {
        _ = arena;
        const self: *Files = @ptrCast(@alignCast(ctx));
        return self.map.get(path) orelse error.SourceNotFound;
    }

    fn loader(self: *Files) iconfont.Loader {
        return .{ .ctx = self, .readFn = read };
    }
};

/// A source font: a square at `A`, a triangle named `tri` at `B`.
fn sourceFont(arena: std.mem.Allocator) ![]const u8 {
    const square = [_]write.Point{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 500 }, .{ .x = 500, .y = 500 }, .{ .x = 500, .y = 0 } };
    const tri = [_]write.Point{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 300 }, .{ .x = 200, .y = 0 } };
    return write.write(arena, .{
        .names = .{ .family = "Src", .unique = "Src", .full = "Src", .version = "Version 1.0", .postscript = "Src" },
        .ascent = 800,
        .descent = -200,
        .glyphs = &.{
            .{ .name = ".notdef", .advance = 500 },
            .{ .name = "square", .advance = 600, .contours = &.{&square}, .codepoints = &.{'A'} },
            .{ .name = "tri", .advance = 200, .contours = &.{&tri}, .codepoints = &.{'B'} },
        },
    });
}

const list_zon =
    \\.{
    \\    .fonts = .{ .{ .file = "test-icons", .family = "Test Icons" }, .{ .file = "second", .family = "Second" } },
    \\    .sets = .{
    \\        .{ .id = "a", .file = "a.ttf", .title = "Set A", .version = "1.0", .author = "A. Author", .license = "SIL OFL 1.1", .license_files = .{"a/OFL.txt"}, .notes = "Say A." },
    \\        .{ .id = "b", .dir = "b", .title = "Set B", .license = "CC0", .fit = .{ .scale = 0.5, .x = .ink, .y = .ink } },
    \\    },
    \\    .icons = .{
    \\        .{ .name = "sq", .code = 0xE001, .set = "a", .glyph = .{ .codepoint = 'A' } },
    \\        .{ .name = "tri", .code = 0xE002, .set = "a", .glyph = .{ .name = "tri" }, .fit = .{ .x = .center }, .provisional = true },
    \\        .{ .name = "box", .code = 0xE003, .set = "b", .glyph = .{ .svg = "box.svg" } },
    \\        .{ .name = "other", .code = 0xE001, .set = "a", .glyph = .{ .codepoint = 'A' }, .font = "second" },
    \\    },
    \\}
;

fn files(arena: std.mem.Allocator) !Files {
    var f: Files = .{};
    try f.map.put(arena, "a.ttf", try sourceFont(arena));
    try f.map.put(arena, "a/OFL.txt", "The license\r\ntext.\r\n");
    try f.map.put(arena, "b/box.svg", "<svg viewBox=\"0 0 20 20\"><rect x=\"5\" y=\"5\" width=\"10\" height=\"10\"/></svg>");
    try f.map.put(arena, "b/stroke.svg", "<svg viewBox=\"0 0 20 20\"><path d=\"M0 0L9 9\" stroke=\"#000\"/></svg>");
    return f;
}

fn parse(arena: std.mem.Allocator, zon: [:0]const u8) !iconfont.List {
    var diag: std.zon.parse.Diagnostics = undefined;
    return iconfont.parse(testing.allocator, arena, zon, &diag);
}

/// The box and advance of `cp`'s glyph in `ttf`.
fn glyphAt(arena: std.mem.Allocator, ttf: []const u8, cp: u21) !struct { box: outline.Box, advance: u16 } {
    const font = try Sfnt.init(arena, ttf, .{ .check = true });
    const g = font.getGlyphIndex(cp) orelse return error.TestGlyphMissing;
    const o = try outline.fromVertices(arena, try font.glyphShape(arena, g), 0.1);
    return .{ .box = outline.box(o) orelse return error.TestGlyphEmpty, .advance = font.getGlyphMetrics(g).advance_width };
}

fn expectBox(min: outline.V2, max: outline.V2, b: outline.Box, tolerance: f64) !void {
    inline for (0..2) |i| {
        try testing.expectApproxEqAbs(min[i], b.min[i], tolerance);
        try testing.expectApproxEqAbs(max[i], b.max[i], tolerance);
    }
}

test "iconfont: glyphs from a font and an SVG file, placed by their fits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var f = try files(arena);
    const list = try parse(arena, list_zon);
    var diag: iconfont.Diagnostic = .{};
    const out = try iconfont.make(arena, list, f.loader(), &diag);
    try testing.expectEqual(@as(usize, 2), out.len);
    try testing.expectEqualStrings("test-icons", out[0].file);
    const font = try Sfnt.init(arena, out[0].ttf, .{ .check = true });
    try testing.expectEqual(@as(u16, 1000), font.head.?.unitsPerEm());
    try testing.expectEqual(@as(i16, 850), font.hhea.?.ascent());
    // the source em's middle (300) on the output's (350), the advance scaled
    const sq = try glyphAt(arena, out[0].ttf, 0xE001);
    try expectBox(.{ 0, 50 }, .{ 500, 550 }, sq.box, 0);
    try testing.expectEqual(@as(u16, 600), sq.advance);
    // centered in one em
    const tri = try glyphAt(arena, out[0].ttf, 0xE002);
    try expectBox(.{ 400, 50 }, .{ 600, 350 }, tri.box, 0);
    try testing.expectEqual(@as(u16, 1000), tri.advance);
    // half of a 20-unit em scaled to 1000: 25 a unit; ink at zero, its middle on 350
    const box = try glyphAt(arena, out[0].ttf, 0xE003);
    try expectBox(.{ 0, 225 }, .{ 250, 475 }, box.box, 0);
    try testing.expectEqual(@as(u16, 250), box.advance);
    // the second font has its own icon at the same code
    const other = try glyphAt(arena, out[1].ttf, 0xE001);
    try expectBox(.{ 0, 50 }, .{ 500, 550 }, other.box, 0);
    // the same list makes the same bytes
    const again = try iconfont.make(arena, list, f.loader(), &diag);
    try testing.expectEqualSlices(u8, out[0].ttf, again[0].ttf);
    try testing.expectEqualStrings(out[0].license, again[0].license);
}

test "iconfont: the license list names each set, its glyphs and its license" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var f = try files(arena);
    var diag: iconfont.Diagnostic = .{};
    const out = try iconfont.make(arena, try parse(arena, list_zon), f.loader(), &diag);
    const text = out[0].license;
    for ([_][]const u8{
        "Test Icons 1.0",
        "## Set A 1.0",
        "   Author: A. Author\n",
        "   License: SIL OFL 1.1\n",
        "   Say A.\n",
        "     U+E001 sq: U+0041\n",
        "     U+E002 tri: tri, provisional\n",
        "## Set B\n",
        "     U+E003 box: box.svg\n",
        "==== a/OFL.txt ====\n\nThe license\ntext.\n",
    }) |want| {
        if (std.mem.find(u8, text, want) == null) {
            std.debug.print("missing {s} in:\n{s}\n", .{ want, text });
            return error.TestExpectedText;
        }
    }
    try testing.expect(std.mem.findScalar(u8, text, '\r') == null);
    // the second font takes nothing from set B
    try testing.expect(std.mem.find(u8, out[1].license, "Set B") == null);
}

fn expectRefused(err: iconfont.Error, subject: []const u8, zon: [:0]const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var f = try files(arena);
    var diag: iconfont.Diagnostic = .{};
    try testing.expectError(err, iconfont.make(arena, try parse(arena, zon), f.loader(), &diag));
    try testing.expectEqualStrings(subject, diag.subject);
}

fn oneIcon(comptime icon: []const u8) [:0]const u8 {
    return ".{ .fonts = .{ .{ .file = \"t\", .family = \"T\" } }, .sets = .{ .{ .id = \"a\", .file = \"a.ttf\", .title = \"A\", .license = \"L\", .reserved_names = .{\"Tee\"} }, .{ .id = \"b\", .dir = \"b\", .title = \"B\", .license = \"L\" } }, .icons = .{" ++ icon ++ "} }";
}

test "iconfont: what is refused" {
    try expectRefused(error.SetUnknown, "x", oneIcon(".{ .name = \"x\", .code = 1, .set = \"c\", .glyph = .{ .codepoint = 'A' } }"));
    try expectRefused(error.FontUnknown, "x", oneIcon(".{ .name = \"x\", .code = 1, .set = \"a\", .glyph = .{ .codepoint = 'A' }, .font = \"u\" }"));
    try expectRefused(error.GlyphNotFound, "x", oneIcon(".{ .name = \"x\", .code = 1, .set = \"a\", .glyph = .{ .codepoint = 'Z' } }"));
    try expectRefused(error.GlyphNotFound, "x", oneIcon(".{ .name = \"x\", .code = 1, .set = \"a\", .glyph = .{ .name = \"none\" } }"));
    try expectRefused(error.IconCodeTwice, "y", oneIcon(".{ .name = \"x\", .code = 1, .set = \"a\", .glyph = .{ .codepoint = 'A' } }, .{ .name = \"y\", .code = 1, .set = \"a\", .glyph = .{ .codepoint = 'B' } }"));
    try expectRefused(error.IconNameTwice, "x", oneIcon(".{ .name = \"x\", .code = 1, .set = \"a\", .glyph = .{ .codepoint = 'A' } }, .{ .name = \"x\", .code = 2, .set = \"a\", .glyph = .{ .codepoint = 'B' } }"));
    try expectRefused(error.SourceNotFound, "b/none.svg", oneIcon(".{ .name = \"x\", .code = 1, .set = \"b\", .glyph = .{ .svg = \"none.svg\" } }"));
    try expectRefused(error.SetSourceMissing, "x", oneIcon(".{ .name = \"x\", .code = 1, .set = \"b\", .glyph = .{ .codepoint = 'A' } }"));
    try expectRefused(error.ReservedName, "Tee", ".{ .fonts = .{ .{ .file = \"t\", .family = \"My Tee Icons\" } }, .sets = .{ .{ .id = \"a\", .file = \"a.ttf\", .title = \"A\", .license = \"L\", .reserved_names = .{\"Tee\"} } }, .icons = .{ .{ .name = \"x\", .code = 1, .set = \"a\", .glyph = .{ .codepoint = 'A' } } } }");
    // an SVG file's refusal says what refused it
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var f = try files(arena);
    var diag: iconfont.Diagnostic = .{};
    try testing.expectError(error.StrokeUnsupported, iconfont.make(arena, try parse(arena, oneIcon(".{ .name = \"x\", .code = 1, .set = \"b\", .glyph = .{ .svg = \"stroke.svg\" } }")), f.loader(), &diag));
    try testing.expectEqualStrings("b/stroke.svg", diag.subject);
    try testing.expectEqualStrings("stroke", diag.svg.found);
    var zd: std.zon.parse.Diagnostics = undefined;
    try testing.expectError(error.ListInvalid, iconfont.parse(testing.allocator, arena, ".{ .fonts = 1 }", &zd));
}

test "iconfont: a CFF font's cubic curves made quadratic" {
    const data = test_fonts.commit_mono orelse return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var f: Files = .{};
    try f.map.put(arena, "c.otf", data);
    const list = try parse(arena, ".{ .fonts = .{ .{ .file = \"t\", .family = \"T\" } }, .sets = .{ .{ .id = \"c\", .file = \"c.otf\", .title = \"C\", .license = \"L\" } }, .icons = .{ .{ .name = \"o\", .code = 0xE000, .set = \"c\", .glyph = .{ .codepoint = 'O' } } } }");
    var diag: iconfont.Diagnostic = .{};
    const out = try iconfont.make(arena, list, f.loader(), &diag);
    // the source glyph, placed as the fit places it
    const src = try Sfnt.init(arena, data, .{});
    const g = src.getGlyphIndex('O') orelse return error.TestGlyphMissing;
    const so = try outline.fromVertices(arena, try src.glyphShape(arena, g), 0.01);
    const sb = outline.box(so) orelse return error.TestGlyphEmpty;
    const k = 1000 / @as(f64, @floatFromInt(src.head.?.unitsPerEm()));
    const h = src.hhea.?;
    const ty = 350 - k * (@as(f64, @floatFromInt(h.ascent())) + @as(f64, @floatFromInt(h.descent()))) / 2;
    const got = try glyphAt(arena, out[0].ttf, 0xE000);
    try expectBox(sb.min * @as(outline.V2, @splat(k)) + outline.V2{ 0, ty }, sb.max * @as(outline.V2, @splat(k)) + outline.V2{ 0, ty }, got.box, 1);
}
