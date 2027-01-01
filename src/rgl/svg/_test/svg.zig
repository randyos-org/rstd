//! Tests: SVG documents read into shapes and outlines, and what is refused.

const std = @import("std");
const svg = @import("../__root__.zig");
const outline = @import("../../font/outline/__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;
const V2 = outline.V2;

/// The outline of `doc` in its own units (no flip), and its box.
fn boxOf(doc: []const u8) !outline.Box {
    var img = try svg.Image.read(gpa, doc, null);
    defer img.deinit();
    var o = try img.outlineOf(gpa, .identity, 0.001);
    defer o.deinit(gpa);
    return outline.box(o) orelse error.TestExpectedBox;
}

fn expectBox(min: V2, max: V2, b: outline.Box, tolerance: f64) !void {
    inline for (0..2) |i| {
        try testing.expectApproxEqAbs(min[i], b.min[i], tolerance);
        try testing.expectApproxEqAbs(max[i], b.max[i], tolerance);
    }
}

// as Adobe Illustrator writes them, the Entypo+ files among them
const illustrator =
    \\<?xml version="1.0" encoding="utf-8"?>
    \\<!-- Generator: Adobe Illustrator 18.1.1, SVG Export Plug-In . SVG Version: 6.00 Build 0)  -->
    \\<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
    \\<svg version="1.1" id="Dot" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" x="0px" y="0px"
    \\  viewBox="0 0 20 20" enable-background="new 0 0 20 20" xml:space="preserve">
    \\<path d="M7.8,10c0,1.215,0.986,2.2,2.201,2.2S12.2,11.214,12.2,10c0-1.215-0.984-2.199-2.199-2.199S7.8,8.785,7.8,10z"/>
    \\</svg>
;

test "svg: an Illustrator file, its view box and a circle of curves" {
    var img = try svg.Image.read(gpa, illustrator, null);
    defer img.deinit();
    try testing.expectEqual(svg.View{ .x = 0, .y = 0, .width = 20, .height = 20 }, img.view);
    try expectBox(.{ 7.8, 7.801 }, .{ 12.2, 12.2 }, try boxOf(illustrator), 0.01);
}

test "svg: shapes, groups and transforms" {
    try expectBox(.{ 5, 5 }, .{ 15, 15 }, try boxOf("<svg viewBox=\"0 0 20 20\"><circle cx=\"10\" cy=\"10\" r=\"5\"/></svg>"), 0.005);
    try expectBox(.{ 2, 7 }, .{ 18, 13 }, try boxOf("<svg width=\"20\" height=\"20px\"><ellipse cx=\"10\" cy=\"10\" rx=\"8\" ry=\"3\"/></svg>"), 0.005);
    try expectBox(.{ 5, 0 }, .{ 7, 2 }, try boxOf("<svg viewBox=\"0 0 9 9\"><g transform=\"translate(5,0)\"><g transform=\"scale(2)\"><rect width=\"1\" height=\"1\"/></g></g></svg>"), 1e-9);
    try expectBox(.{ 1, 1 }, .{ 9, 5 }, try boxOf("<svg viewBox=\"0 0 9 9\"><rect x=\"1\" y=\"1\" width=\"8\" height=\"4\" rx=\"1\"/></svg>"), 0.005);
    try expectBox(.{ 0, 0 }, .{ 4, 3 }, try boxOf("<svg viewBox=\"0 0 9 9\"><polygon points=\"0,0 4,0 4,3\"/><polyline points=\"1 1, 2 2 1 2\"/></svg>"), 1e-9);
}

test "svg: what draws nothing is passed over" {
    var img = try svg.Image.read(gpa,
        \\<svg viewBox="0 0 24 24" xmlns:sodipodi="x"><title>t &amp; u</title><desc/><metadata><rdf:RDF/></metadata>
        \\<defs><linearGradient id="g"/></defs><sodipodi:namedview/>
        \\<path fill="none" d="M0 0h24v24H0z"/><path style="display:none" d="M0 0h1v1z"/>
        \\<g visibility="hidden"><path d="M0 0h1v1z"/></g><rect width="0" height="5"/>
        \\<path opacity="0" d="M0 0h1v1z"/><path d="M1&#x20;1h2v2z"/></svg>
    , null);
    defer img.deinit();
    try testing.expectEqual(@as(usize, 1), img.shapes.len);
    try testing.expectEqual(V2{ 1, 1 }, img.shapes[0].commands[0].move);
}

fn expectRefused(err: svg.Error, found: []const u8, doc: []const u8) !void {
    var diag: svg.Diagnostic = .{};
    try testing.expectError(err, svg.Image.read(gpa, doc, &diag));
    try testing.expectEqualStrings(found, diag.found);
}

test "svg: what would draw otherwise than filled is refused" {
    try expectRefused(error.StrokeUnsupported, "stroke", "<svg viewBox=\"0 0 1 1\"><path d=\"M0 0L1 1\" fill=\"none\" stroke=\"#000\"/></svg>");
    try expectRefused(error.StrokeUnsupported, "stroke", "<svg viewBox=\"0 0 1 1\"><g style=\"stroke: red\"><rect width=\"1\" height=\"1\"/></g></svg>");
    try expectRefused(error.StrokeUnsupported, "line", "<svg viewBox=\"0 0 1 1\"><line x2=\"1\" y2=\"1\"/></svg>");
    try expectRefused(error.UseUnsupported, "use", "<svg viewBox=\"0 0 1 1\"><use href=\"#a\"/></svg>");
    try expectRefused(error.TextUnsupported, "text", "<svg viewBox=\"0 0 1 1\"><text>A</text></svg>");
    try expectRefused(error.ImageUnsupported, "image", "<svg viewBox=\"0 0 1 1\"><image href=\"a.png\"/></svg>");
    try expectRefused(error.GradientUnsupported, "fill", "<svg viewBox=\"0 0 1 1\"><path fill=\"url(#g)\" d=\"M0 0h1v1z\"/></svg>");
    try expectRefused(error.ClipPathUnsupported, "clip-path", "<svg viewBox=\"0 0 1 1\"><g clip-path=\"url(#c)\"/></svg>");
    try expectRefused(error.MaskUnsupported, "mask", "<svg viewBox=\"0 0 1 1\"><path mask=\"url(#m)\" d=\"M0 0h1v1z\"/></svg>");
    try expectRefused(error.OpacityUnsupported, "fill-opacity", "<svg viewBox=\"0 0 1 1\"><path fill-opacity=\"0.5\" d=\"M0 0h1v1z\"/></svg>");
    try expectRefused(error.StyleSheetUnsupported, "style", "<svg viewBox=\"0 0 1 1\"><style>path{fill:red}</style></svg>");
    try expectRefused(error.ElementUnsupported, "foreignObject", "<svg viewBox=\"0 0 1 1\"><foreignObject/></svg>");
    try expectRefused(error.TransformInvalid, "transform", "<svg viewBox=\"0 0 1 1\"><g transform=\"skewX(1 2)\"/></svg>");
}

test "svg: the document itself" {
    try expectRefused(error.SizeMissing, "svg", "<svg width=\"100%\" height=\"100%\"/>");
    try expectRefused(error.ViewBoxInvalid, "viewBox", "<svg viewBox=\"0 0 -1 1\"/>");
    try expectRefused(error.ViewBoxInvalid, "viewBox", "<svg viewBox=\"0 0 1\"/>");
    try testing.expectError(error.NoSvgElement, svg.Image.read(gpa, "<html/>", null));
    try testing.expectError(error.NoSvgElement, svg.Image.read(gpa, "<?xml version=\"1.0\"?>", null));
    try testing.expectError(error.DtdUnsupported, svg.Image.read(gpa, "<!DOCTYPE svg [<!ENTITY a \"b\">]><svg viewBox=\"0 0 1 1\"/>", null));
    try testing.expectError(error.XmlInvalid, svg.Image.read(gpa, "<svg viewBox=\"0 0 1 1\"><g></svg>", null));
    try testing.expectError(error.XmlInvalid, svg.Image.read(gpa, "<svg viewBox=\"0 0 1 1\"><path d=\"M0 0/></svg>", null));
}

/// The signed areas of the outline's contours, counterclockwise positive.
fn areas(doc: []const u8, out: []f64) !void {
    var img = try svg.Image.read(gpa, doc, null);
    defer img.deinit();
    var o = try img.outlineOf(gpa, .identity, 0.01);
    defer o.deinit(gpa);
    try testing.expectEqual(out.len, o.contours.len);
    for (o.contours, out) |c, *a| {
        a.* = 0;
        for (c, 0..) |p, i| {
            const q = c[(i + 1) % c.len];
            a.* += (p.p[0] * q.p[1] - q.p[0] * p.p[1]) / 2;
        }
    }
}

test "svg: fill rules made TrueType's, filled clockwise" {
    // three squares one in another, all drawn the same way round
    const nested = "M0 0h9v9H0z M2 2h5v5H2z M3 3h3v3H3z";
    var a: [3]f64 = undefined;
    try areas("<svg viewBox=\"0 0 9 9\"><path fill-rule=\"evenodd\" d=\"" ++ nested ++ "\"/></svg>", &a);
    try testing.expect(a[0] < 0 and a[1] > 0 and a[2] < 0);
    // nonzero: as drawn, all filled, turned clockwise together
    try areas("<svg viewBox=\"0 0 9 9\"><path d=\"" ++ nested ++ "\"/></svg>", &a);
    try testing.expect(a[0] < 0 and a[1] < 0 and a[2] < 0);
    // a hole drawn the other way stays a hole
    var b: [2]f64 = undefined;
    try areas("<svg viewBox=\"0 0 9 9\"><path d=\"M0 0h9v9H0z M2 2v5h5V2z\"/></svg>", &b);
    try testing.expect(b[0] < 0 and b[1] > 0);
    // the fill rule is inherited
    try areas("<svg viewBox=\"0 0 9 9\"><g style=\"fill-rule:evenodd\"><path d=\"M0 0h9v9H0z M2 2h5v5H2z\"/></g></svg>", &b);
    try testing.expect(b[0] < 0 and b[1] > 0);
}
