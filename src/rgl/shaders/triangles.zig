//! rgl's 3-D triangles (`three.drawTriangles`, #1109): clip-space vertices
//! with color and texture coordinates, interpolated perspective-correct.
//! Each draw binds a texture; a white texel when it has none.

const std = @import("std");
const spirv = std.spirv;
pub const shader_opts = @import("shader_opts");

const shader_mod = @import("rstd").rgl.shaders;
const lib = shader_mod.lib;
const types = shader_mod.types;
const Vec2 = types.Vec2;
const Vec4 = types.Vec4;
const param = lib.compile.param;
const input = lib.compile.input;

const param_color = param("color", Vec4, 0);
const param_uv = param("uv", Vec2, 1);

const main = lib.compile.exportShaderMain(struct {
    pub const vert = vertMain;
    pub const frag = fragMain;
});
comptime {
    _ = main;
}

const texture = lib.compile.constImage("texture", 0, 0);

const in_pos = input("pos", Vec4, 0);
const in_color = input("vertex_color", Vec4, 1);
const in_uv = input("vertex_uv", Vec2, 2);

fn vertMain() callconv(.spirv_vertex) void {
    const p = in_pos.*;
    // three's clip space has y up, Vulkan's y down
    spirv.position_out.* = .{ p[0], -p[1], p[2], p[3] };
    param_color.* = in_color.*;
    param_uv.* = in_uv.*;
}

fn fragMain() callconv(.{ .spirv_fragment = .{} }) void {
    // straight alpha in; premultiplied out, as the blend expects
    const c = spirv.imageSampleImplicitLod(texture, param_uv.*) * param_color.*;
    lib.compile.frag_color_out.* = lib.coords.rgbPreMulAlpha(lib.coords.rgb(c), c[3]);
}
