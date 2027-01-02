//! SVG's basic shapes drawn as paths: `rect` with its corner radii,
//! `circle`, `ellipse`, `polygon` and `polyline` (filled, so closed). A
//! shape of zero size draws nothing, as SVG says.

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const xml = rstd.xml;
const path = @import("path.zig");
const style = @import("style.zig");

const Pen = path.Pen;

pub const Kind = enum { rect, circle, ellipse, polygon, polyline };

pub fn kind(name: []const u8) ?Kind {
    return std.meta.stringToEnum(Kind, name);
}

pub fn draw(pen: *Pen, k: Kind, el: xml.Element, diag: *types.Diagnostic) types.Error!void {
    switch (k) {
        .rect => {
            const x = try attr(el, "x", 0, diag);
            const y = try attr(el, "y", 0, diag);
            const w = try attr(el, "width", 0, diag);
            const h = try attr(el, "height", 0, diag);
            if (w <= 0 or h <= 0) return;
            // one radius given stands for both
            const rx0 = try optional(el, "rx", diag);
            const ry0 = try optional(el, "ry", diag);
            const rx = @min(@max(rx0 orelse ry0 orelse 0, 0), w / 2);
            const ry = @min(@max(ry0 orelse rx0 orelse 0, 0), h / 2);
            if (rx == 0 or ry == 0) {
                try pen.moveTo(.{ x, y });
                try pen.lineTo(.{ x + w, y });
                try pen.lineTo(.{ x + w, y + h });
                try pen.lineTo(.{ x, y + h });
                return pen.close();
            }
            const r: @Vector(2, f64) = .{ rx, ry };
            try pen.moveTo(.{ x + rx, y });
            try pen.lineTo(.{ x + w - rx, y });
            try pen.arcTo(r, 0, false, true, .{ x + w, y + ry });
            try pen.lineTo(.{ x + w, y + h - ry });
            try pen.arcTo(r, 0, false, true, .{ x + w - rx, y + h });
            try pen.lineTo(.{ x + rx, y + h });
            try pen.arcTo(r, 0, false, true, .{ x, y + h - ry });
            try pen.lineTo(.{ x, y + ry });
            try pen.arcTo(r, 0, false, true, .{ x + rx, y });
            return pen.close();
        },
        .circle, .ellipse => {
            const cx = try attr(el, "cx", 0, diag);
            const cy = try attr(el, "cy", 0, diag);
            const rx = if (k == .circle) try attr(el, "r", 0, diag) else try attr(el, "rx", 0, diag);
            const ry = if (k == .circle) rx else try attr(el, "ry", 0, diag);
            if (rx <= 0 or ry <= 0) return;
            const r: @Vector(2, f64) = .{ rx, ry };
            try pen.moveTo(.{ cx + rx, cy });
            try pen.arcTo(r, 0, false, true, .{ cx, cy + ry });
            try pen.arcTo(r, 0, false, true, .{ cx - rx, cy });
            try pen.arcTo(r, 0, false, true, .{ cx, cy - ry });
            try pen.arcTo(r, 0, false, true, .{ cx + rx, cy });
            return pen.close();
        },
        .polygon, .polyline => {
            var s: path.Scanner = .{ .s = el.get("points") orelse "" };
            s.spaces();
            var first = true;
            while (!s.atEnd()) {
                const px = s.number() catch return refuse(diag, "points");
                s.separator();
                const py = s.number() catch return refuse(diag, "points");
                s.separator();
                if (first) try pen.moveTo(.{ px, py }) else try pen.lineTo(.{ px, py });
                first = false;
            }
            return pen.close();
        },
    }
}

fn attr(el: xml.Element, name: []const u8, default: f64, diag: *types.Diagnostic) types.Error!f64 {
    return try optional(el, name, diag) orelse default;
}

fn optional(el: xml.Element, name: []const u8, diag: *types.Diagnostic) types.Error!?f64 {
    const v = el.get(name) orelse return null;
    return style.number(v) catch refuse(diag, name);
}

fn refuse(diag: *types.Diagnostic, name: []const u8) types.Error {
    diag.found = name;
    return error.NumberInvalid;
}
