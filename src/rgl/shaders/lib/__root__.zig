pub const compile = @import("compile.zig");
pub const coords = @import("coords.zig");
pub const math = @import("math.zig");
pub const sdf = @import("sdf.zig");

const rstd = @import("rstd");
pub const types = rstd.rgl.shaders.types;
const layout = rstd.rgl.shaders.layout;
const V2f32 = types.V2f32;

pub const Globals = layout.Globals(V2f32);
pub const globals = @extern(*addrspace(.push_constant) const Globals, .{
    .name = "globals",
});
