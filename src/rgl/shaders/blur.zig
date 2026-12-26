//! The blur pass (N345): the RAD Debugger's two passes of a Gaussian blur
//! (`r_window_submit` and its blur shader, `src/render/d3d11/render_d3d11.*`,
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools) with the software path's taps (`rgl.blur`): one texel apart, the
//! weights of `blur.weights`, summed in its order, the edges clamped by the
//! sampler. Across, the target is read into a float scratch image; down,
//! the scratch is read and written back opaque inside the area's rounded
//! mask, alpha 0 outside it for the blend to leave the target as it was.

const std = @import("std");
const spirv = std.spirv;
pub const shader_opts = @import("shader_opts");

const shader_mod = @import("rstd").rgl.shaders;
const lib = shader_mod.lib;
const types = shader_mod.types;
const Vec2 = types.Vec2;
const Vec4 = types.Vec4;

const Globals = shader_mod.layout.BlurGlobals(Vec2, Vec4);
const globals = @extern(*addrspace(.push_constant) const Globals, .{ .name = "blur_globals" });

const main = lib.compile.exportShaderMain(struct {
    pub const vert = vertMain;
    pub const frag = fragMain;
});
comptime {
    _ = main;
}

const source = lib.compile.constImage("source", 0, 0);

/// The whole target; the scissor keeps what is drawn.
fn vertMain() callconv(.spirv_vertex) void {
    const corner = lib.coords.quadCorner(spirv.vertex_index);
    spirv.position_out.* = .{ corner[0] * 2 - 1, corner[1] * 2 - 1, 0, 1 };
}

fn fragMain() callconv(.{ .spirv_fragment = .{} }) void {
    const g = globals.*;
    const p = spirv.frag_coord;
    // the texel at the pixel's center, and its neighbors a texel apart
    const center: Vec2 = .{ p[0], p[1] };
    var c = texel(g, center) * @as(Vec4, @splat(g.scale));
    var i: u32 = 1;
    while (i < g.count) : (i += 1) {
        const x: f32 = @floatFromInt(i);
        const w = g.scale * @exp(-x * x / g.two_variance);
        const d: Vec2 = .{ g.direction[0] * x, g.direction[1] * x };
        c += (texel(g, center - d) + texel(g, center + d)) * @as(Vec4, @splat(w));
    }
    var alpha: f32 = 1;
    if (g.mask != 0) {
        const px = p[0] - g.center[0];
        const py = p[1] - g.center[1];
        if (!inside(px, py, g.half, g.radii)) alpha = 0;
    }
    lib.compile.frag_color_out.* = .{ c[0], c[1], c[2], alpha };
}

fn texel(g: Globals, at: Vec2) Vec4 {
    return spirv.imageSampleImplicitLod(source, at / g.viewport);
}

/// `blur.zig`'s `inside`: the area's rounded rectangle, 2 pixels in, where
/// the coverage is at least 0.9; radii by `rect.Corner`.
fn inside(px: f32, py: f32, half: Vec2, radii: Vec4) bool {
    const r = if (px < 0) (if (py < 0) radii[0] else radii[1]) else if (py < 0) radii[2] else radii[3];
    const qx = @max(@abs(px) - half[0] + r, 0);
    const qy = @max(@abs(py) - half[1] + r, 0);
    const sdf = @sqrt(qx * qx + qy * qy) - r;
    const t = @min(@max(sdf / 2, 0), 1);
    return 1 - t * t * (3 - 2 * t) >= 0.9;
}
