//! The presentation properties that decide whether and how an element is
//! filled, from its attributes and its `style` attribute, the inherited
//! ones taken from its parent.

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const xml = rstd.xml;
const path = @import("path.zig");

pub const Style = struct {
    // inherited
    fill: bool = true,
    stroke: bool = false,
    stroke_width_zero: bool = false,
    rule: types.FillRule = .nonzero,
    visible: bool = true,
    // not inherited
    displayed: bool = true,
    /// `opacity` or `fill-opacity` of zero.
    transparent: bool = false,

    /// What `el` draws with, given its parent's style.
    pub fn of(parent: Style, el: xml.Element, diag: *types.Diagnostic) types.Error!Style {
        var s = parent;
        s.displayed = true;
        s.transparent = false;
        for (el.attributes) |a| try s.set(a.name, a.value, diag);
        // the style attribute wins over the attributes
        if (el.get("style")) |css| {
            var it = std.mem.splitScalar(u8, css, ';');
            while (it.next()) |decl| {
                const colon = std.mem.findScalar(u8, decl, ':') orelse continue;
                try s.set(trim(decl[0..colon]), trim(decl[colon + 1 ..]), diag);
            }
        }
        return s;
    }

    /// Whether a shape in this style draws anything; refuses a stroke.
    pub fn draws(self: Style, diag: *types.Diagnostic) types.Error!bool {
        if (!self.displayed or !self.visible or self.transparent) return false;
        if (self.stroke and !self.stroke_width_zero) {
            diag.found = "stroke";
            return error.StrokeUnsupported;
        }
        return self.fill;
    }

    fn set(self: *Style, name: []const u8, value: []const u8, diag: *types.Diagnostic) types.Error!void {
        const eql = std.mem.eql;
        const none = eql(u8, value, "none");
        if (eql(u8, value, "inherit")) return;
        if (eql(u8, name, "fill")) {
            if (std.mem.startsWith(u8, value, "url(")) return refuse(diag, name, error.GradientUnsupported);
            self.fill = !none;
        } else if (eql(u8, name, "stroke")) {
            if (std.mem.startsWith(u8, value, "url(")) return refuse(diag, name, error.GradientUnsupported);
            self.stroke = !none;
        } else if (eql(u8, name, "stroke-width")) {
            self.stroke_width_zero = (number(value) catch return refuse(diag, name, error.NumberInvalid)) == 0;
        } else if (eql(u8, name, "fill-rule")) {
            self.rule = if (eql(u8, value, "evenodd")) .evenodd else .nonzero;
        } else if (eql(u8, name, "display")) {
            self.displayed = !none;
        } else if (eql(u8, name, "visibility")) {
            self.visible = eql(u8, value, "visible");
        } else if (eql(u8, name, "opacity") or eql(u8, name, "fill-opacity")) {
            const v = number(value) catch return refuse(diag, name, error.NumberInvalid);
            if (v <= 0) self.transparent = true else if (v < 1) return refuse(diag, name, error.OpacityUnsupported);
        } else if (eql(u8, name, "clip-path")) {
            if (!none) return refuse(diag, name, error.ClipPathUnsupported);
        } else if (eql(u8, name, "mask")) {
            if (!none) return refuse(diag, name, error.MaskUnsupported);
        } else if (eql(u8, name, "filter")) {
            if (!none) return refuse(diag, name, error.FilterUnsupported);
        }
    }
};

fn refuse(diag: *types.Diagnostic, name: []const u8, err: types.Error) types.Error {
    diag.found = name;
    return err;
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// A length or number, in user units: no unit or `px`; a percentage is
/// refused, as are other units.
pub fn number(value: []const u8) error{PathInvalid}!f64 {
    var s: path.Scanner = .{ .s = trim(value) };
    const v = try s.number();
    const rest = s.s[s.i..];
    if (rest.len != 0 and !std.mem.eql(u8, rest, "px")) return error.PathInvalid;
    return v;
}
