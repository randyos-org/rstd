//! SVG's `transform` attribute: a list of `matrix`, `translate`, `scale`,
//! `rotate`, `skewX` and `skewY`, applied right to left, after fontello/svgpath
//! `lib/transform_parse.js` (MIT, Copyright (C) 2013-2015 by Vitaly Puzrin),
//! but a malformed one is refused rather than skipped.

const std = @import("std");
const rstd = @import("rstd");
const outline = rstd.rgl.font.outline;
const path = @import("path.zig");

const Affine = outline.Affine;

pub const Error = error{TransformInvalid};

/// The transform that the list `text` names.
pub fn parse(text: []const u8) Error!Affine {
    var s: path.Scanner = .{ .s = text };
    var m: Affine = .identity;
    s.separator();
    while (!s.atEnd()) {
        const start = s.i;
        while (s.i < text.len and std.ascii.isAlphabetic(text[s.i])) s.i += 1;
        const name = text[start..s.i];
        s.spaces();
        if (s.atEnd() or text[s.i] != '(') return error.TransformInvalid;
        s.i += 1;
        var v: [6]f64 = undefined;
        var n: usize = 0;
        s.spaces();
        while (!s.atEnd() and text[s.i] != ')') {
            if (n == v.len) return error.TransformInvalid;
            v[n] = s.number() catch return error.TransformInvalid;
            n += 1;
            s.separator();
        }
        if (s.atEnd()) return error.TransformInvalid;
        s.i += 1;
        m = m.after(try one(name, v[0..n]));
        s.separator();
    }
    return m;
}

fn one(name: []const u8, v: []const f64) Error!Affine {
    const eql = std.mem.eql;
    if (eql(u8, name, "matrix") and v.len == 6) return .{ .a = v[0], .b = v[1], .c = v[2], .d = v[3], .e = v[4], .f = v[5] };
    if (eql(u8, name, "translate") and (v.len == 1 or v.len == 2)) return .translate(v[0], if (v.len == 2) v[1] else 0);
    if (eql(u8, name, "scale") and (v.len == 1 or v.len == 2)) return .scale(v[0], if (v.len == 2) v[1] else v[0]);
    if (eql(u8, name, "rotate") and v.len == 1) return .rotate(v[0]);
    if (eql(u8, name, "rotate") and v.len == 3)
        return Affine.translate(v[1], v[2]).after(Affine.rotate(v[0])).after(Affine.translate(-v[1], -v[2]));
    if (eql(u8, name, "skewX") and v.len == 1) return .skewX(v[0]);
    if (eql(u8, name, "skewY") and v.len == 1) return .skewY(v[0]);
    return error.TransformInvalid;
}
