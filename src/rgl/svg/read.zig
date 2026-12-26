//! An SVG file read into filled shapes, as Fontello's importer takes one
//! (fontello/fontello `client/fontello/app/import/_svg_image_flatten.js`,
//! MIT, Copyright (C) 2011 by Vitaly Puzrin): paths and basic shapes in
//! groups, their transforms applied; titles, descriptions, metadata,
//! definitions and other namespaces' elements passed over. What would draw
//! otherwise than filled (strokes, clips, masks, references, text, images,
//! gradients, style sheets) is refused, not dropped.

const std = @import("std");
const outline = @import("../font/outline/__root__.zig");
const types = @import("types.zig");
const xml = @import("../../xml.zig");
const path = @import("path.zig");
const shapes = @import("shapes.zig");
const style_ = @import("style.zig");
const transform = @import("transform.zig");

const Allocator = std.mem.Allocator;
const Affine = outline.Affine;
const Style = style_.Style;

pub const Result = struct { view: types.View, shapes: []const types.Shape };

const Frame = struct { m: Affine, style: Style, skip: bool };

/// Reads `src` with everything it holds allocated in `arena`.
pub fn read(arena: Allocator, src: []const u8, diag: *types.Diagnostic) types.Error!Result {
    var reader: xml.Reader = .{ .src = src };
    var stack: std.ArrayList(Frame) = .empty;
    var out: std.ArrayList(types.Shape) = .empty;
    var view: ?types.View = null;
    while (true) {
        diag.offset = reader.i;
        const ev = try reader.next(arena) orelse break;
        const el = switch (ev) {
            .close => {
                _ = stack.pop();
                continue;
            },
            .open => |el| el,
        };
        diag.found = el.name;
        if (stack.items.len == 0) {
            if (view != null or !std.mem.eql(u8, el.name, "svg")) return error.NoSvgElement;
            view = try viewOf(el, diag);
            const s = try Style.of(.{}, el, diag);
            try stack.append(arena, .{ .m = try transformOf(el, false, diag), .style = s, .skip = !s.displayed });
            continue;
        }
        const parent = stack.items[stack.items.len - 1];
        if (parent.skip or passedOver(el.name)) {
            try stack.append(arena, .{ .m = parent.m, .style = parent.style, .skip = true });
            continue;
        }
        const s = try Style.of(parent.style, el, diag);
        const m = parent.m.after(try transformOf(el, true, diag));
        diag.found = el.name;
        if (isGroup(el.name)) {
            try stack.append(arena, .{ .m = m, .style = s, .skip = !s.displayed });
            continue;
        }
        // a shape's children (titles, animations) draw nothing here
        try stack.append(arena, .{ .m = m, .style = s, .skip = true });
        const k = shapes.kind(el.name);
        if (k == null and !std.mem.eql(u8, el.name, "path")) return refused(el.name);
        if (!try s.draws(diag)) continue;
        var pen: path.Pen = .{ .gpa = arena, .m = m };
        if (k) |shape| {
            try shapes.draw(&pen, shape, el, diag);
        } else path.draw(&pen, el.get("d") orelse "") catch |err| {
            diag.found = "d";
            return err;
        };
        if (pen.commands.items.len != 0) try out.append(arena, .{ .rule = s.rule, .commands = pen.commands.items });
    }
    return .{ .view = view orelse return error.NoSvgElement, .shapes = out.items };
}

fn isGroup(name: []const u8) bool {
    return std.mem.eql(u8, name, "g") or std.mem.eql(u8, name, "a") or std.mem.eql(u8, name, "svg");
}

/// Elements that draw nothing themselves, as Fontello's quiet tags, and
/// those of other namespaces (an editor's own data).
fn passedOver(name: []const u8) bool {
    if (std.mem.findScalar(u8, name, ':') != null) return true;
    for ([_][]const u8{ "title", "desc", "metadata", "defs", "symbol" }) |q| if (std.mem.eql(u8, name, q)) return true;
    return false;
}

fn refused(name: []const u8) types.Error {
    const eql = std.mem.eql;
    if (eql(u8, name, "line")) return error.StrokeUnsupported;
    if (eql(u8, name, "use")) return error.UseUnsupported;
    if (eql(u8, name, "text") or eql(u8, name, "tspan") or eql(u8, name, "textPath")) return error.TextUnsupported;
    if (eql(u8, name, "image")) return error.ImageUnsupported;
    if (eql(u8, name, "linearGradient") or eql(u8, name, "radialGradient") or eql(u8, name, "pattern")) return error.GradientUnsupported;
    if (eql(u8, name, "clipPath")) return error.ClipPathUnsupported;
    if (eql(u8, name, "mask")) return error.MaskUnsupported;
    if (eql(u8, name, "filter")) return error.FilterUnsupported;
    if (eql(u8, name, "style")) return error.StyleSheetUnsupported;
    return error.ElementUnsupported;
}

fn transformOf(el: xml.Element, nested: bool, diag: *types.Diagnostic) types.Error!Affine {
    var m: Affine = .identity;
    // a nested svg is placed at its x and y
    if (nested and std.mem.eql(u8, el.name, "svg")) {
        if (el.get("viewBox") != null) return refusedNested(diag);
        m = .translate(try num(el, "x", diag) orelse 0, try num(el, "y", diag) orelse 0);
    }
    const t = el.get("transform") orelse return m;
    return m.after(transform.parse(t) catch {
        diag.found = "transform";
        return error.TransformInvalid;
    });
}

/// A nested svg with a view box of its own would need its viewport.
fn refusedNested(diag: *types.Diagnostic) types.Error {
    diag.found = "viewBox";
    return error.ElementUnsupported;
}

fn viewOf(el: xml.Element, diag: *types.Diagnostic) types.Error!types.View {
    if (el.get("viewBox")) |vb| {
        var s: path.Scanner = .{ .s = vb };
        var v: [4]f64 = undefined;
        s.spaces();
        for (&v) |*x| {
            x.* = s.number() catch return invalidView(diag);
            s.separator();
        }
        if (!s.atEnd() or v[2] <= 0 or v[3] <= 0) return invalidView(diag);
        return .{ .x = v[0], .y = v[1], .width = v[2], .height = v[3] };
    }
    // a percentage of a viewport says nothing of the drawing's size
    for ([_][]const u8{ "width", "height" }) |name| {
        const v = el.get(name) orelse return error.SizeMissing;
        if (std.mem.endsWith(u8, v, "%")) return error.SizeMissing;
    }
    const w = try num(el, "width", diag) orelse return error.SizeMissing;
    const h = try num(el, "height", diag) orelse return error.SizeMissing;
    if (w <= 0 or h <= 0) return invalidView(diag);
    return .{ .width = w, .height = h };
}

fn invalidView(diag: *types.Diagnostic) types.Error {
    diag.found = "viewBox";
    return error.ViewBoxInvalid;
}

fn num(el: xml.Element, name: []const u8, diag: *types.Diagnostic) types.Error!?f64 {
    const v = el.get(name) orelse return null;
    return style_.number(v) catch {
        diag.found = name;
        return error.NumberInvalid;
    };
}
