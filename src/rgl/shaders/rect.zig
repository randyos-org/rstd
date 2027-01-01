//! Rectangle instances (`rgl.rect`, N258): one quad per instance, shaded
//! as `rect.zig`'s `shade` shades a pixel, its port of the RAD Debugger's
//! rectangle shader (`src/render/d3d11/render_d3d11.mdesk`, commit d33d0a49
//! of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools). The
//! output is linear with straight alpha, for an sRGB target and the blend
//! `src_alpha, one_minus_src_alpha`; where `shade` draws nothing, alpha 0.

const std = @import("std");
const spirv = std.spirv;
pub const shader_opts = @import("shader_opts");

const shader_mod = @import("rstd").rgl.shaders;
const lib = shader_mod.lib;
const types = shader_mod.types;
const Vec2 = types.Vec2;
const Vec4 = types.Vec4;
const param = lib.compile.param;
const paramFlat = lib.compile.paramFlat;
const input = lib.compile.input;

const Globals = shader_mod.layout.RectGlobals(Vec2, Vec4);
const globals = @extern(*addrspace(.push_constant) const Globals, .{ .name = "rect_globals" });

const main = lib.compile.exportShaderMain(struct {
    pub const vert = vertMain;
    pub const frag = fragMain;
});
comptime {
    _ = main;
}

const texture = lib.compile.constImage("texture", 0, 0);

const in_dst = input("dst", Vec4, 0);
const in_src = input("src", Vec4, 1);
const in_c0 = input("color0", Vec4, 2);
const in_c1 = input("color1", Vec4, 3);
const in_c2 = input("color2", Vec4, 4);
const in_c3 = input("color3", Vec4, 5);
const in_radii = input("radii", Vec4, 6);
const in_style = input("style", Vec4, 7);

// (u, v) varies per pixel; the rest is the instance's
const param_uv = param("uv", Vec2, 0);
const param_half = paramFlat("half", Vec2, 1);
const param_src = paramFlat("src_px", Vec4, 2);
const param_c0 = paramFlat("c0", Vec4, 3);
const param_c1 = paramFlat("c1", Vec4, 4);
const param_c2 = paramFlat("c2", Vec4, 5);
const param_c3 = paramFlat("c3", Vec4, 6);
const param_radii = paramFlat("radii_px", Vec4, 7);
const param_style = paramFlat("style_px", Vec4, 8);

fn vertMain() callconv(.spirv_vertex) void {
    const corner = lib.coords.quadCorner(spirv.vertex_index);
    const dst = in_dst.*;
    const style = in_style.*;
    // the corner in the rectangle's own space, the right edge sheared down
    const px = dst[0] + corner[0] * (dst[2] - dst[0]);
    const py = dst[1] + corner[1] * (dst[3] - dst[1]) + corner[0] * style[3];
    const g = globals.*;
    const x = g.xform_x[0] * px + g.xform_x[1] * py + g.xform_x[2];
    const y = g.xform_y[0] * px + g.xform_y[1] * py + g.xform_y[2];
    spirv.position_out.* = lib.coords.fromScreenToNdc(.{ x, y }, g.viewport);

    param_uv.* = corner;
    param_half.* = .{ @abs(dst[2] - dst[0]) / 2 * g.scale[0], @abs(dst[3] - dst[1]) / 2 * g.scale[1] };
    param_src.* = in_src.*;
    param_c0.* = in_c0.*;
    param_c1.* = in_c1.*;
    param_c2.* = in_c2.*;
    param_c3.* = in_c3.*;
    param_radii.* = in_radii.*;
    param_style.* = style;
}

fn fragMain() callconv(.{ .spirv_fragment = .{} }) void {
    const uv = param_uv.*;
    const u = uv[0];
    const v = uv[1];
    const half = param_half.*;
    const style = param_style.*;
    const border = style[0];
    const softness = style[1];
    const radius = cornerScalar(param_radii.*, u, v);
    const at: Vec2 = .{ (2 * u - 1) * half[0], (2 * v - 1) * half[1] };
    const inset: Vec2 = .{ half[0] - 2 * softness, half[1] - 2 * softness };

    var border_t: f32 = 1;
    if (border > 0) {
        const inner: Vec2 = .{ inset[0] - border, inset[1] - border };
        border_t = smoothstep(2 * softness, distance(at, inner, @max(radius - border, 0)));
    }
    if (border_t < 0.001) {
        lib.compile.frag_color_out.* = @splat(0);
        return;
    }
    var corner_t: f32 = 1;
    if (radius > 0 or softness > 0.75) corner_t = 1 - smoothstep(2 * softness, distance(at, inset, radius));

    const g = globals.*;
    var c: Vec4 = @splat(1);
    if (g.textured != 0 and style[2] == 0) {
        const src = param_src.*;
        const tuv: Vec2 = .{ (src[0] + u * (src[2] - src[0])) / g.texture_size[0], (src[1] + v * (src[3] - src[1])) / g.texture_size[1] };
        const s = spirv.imageSampleImplicitLod(texture, tuv);
        c = .{ decode(s[0]), decode(s[1]), decode(s[2]), s[3] };
    }
    const tint = cornerVec(param_c0.*, param_c1.*, param_c2.*, param_c3.*, u, v);
    c *= tint;
    c[3] *= g.opacity * corner_t * border_t;
    lib.compile.frag_color_out.* = c;
}

/// `rect.zig`'s `cornerValue`: the two triangles meet on the diagonal from
/// the top left to the bottom right; corners by `rect.Corner`.
fn cornerScalar(r: Vec4, u: f32, v: f32) f32 {
    return if (u <= v) r[0] + v * (r[1] - r[0]) + u * (r[3] - r[1]) else r[0] + u * (r[2] - r[0]) + v * (r[3] - r[2]);
}

fn cornerVec(tl: Vec4, bl: Vec4, tr: Vec4, br: Vec4, u: f32, v: f32) Vec4 {
    const uu: Vec4 = @splat(u);
    const vv: Vec4 = @splat(v);
    return if (u <= v) tl + vv * (bl - tl) + uu * (br - bl) else tl + uu * (tr - tl) + vv * (br - tr);
}

/// `rect.zig`'s `distance`: to a box of half size `h`, corners rounded by `r`.
fn distance(p: Vec2, h: Vec2, r: f32) f32 {
    const dx = @max(@abs(p[0]) - h[0] + r, 0);
    const dy = @max(@abs(p[1]) - h[1] + r, 0);
    return @sqrt(dx * dx + dy * dy) - r;
}

/// `rect.zig`'s `smoothstep`, a step at 0 when `width` is 0.
fn smoothstep(width: f32, x: f32) f32 {
    if (width <= 0) return if (x > 0) 1 else 0;
    const t = @min(@max(x / width, 0), 1);
    return t * t * (3 - 2 * t);
}

/// An sRGB-encoded channel in linear light, as `color.gammaDecodeChannel`.
fn decode(e: f32) f32 {
    const x = @min(@max(e, 0), 1);
    if (x <= 0.0031308 * 12.92) return x / 12.92;
    return @exp(2.4 * @log((x + 0.055) / 1.055));
}
