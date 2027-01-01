//! rgl's 3-D drawing (#817): camera helpers, triangle rasterization with
//! depth, culling and near-plane clipping, and texture sampling. The sw
//! backend draws with it (`sw.drawTriangles`); the vulkan one records the
//! triangles for `vulkan.gpu.Triangles` (#1109).

const camera = @import("camera.zig");
const raster = @import("raster.zig");
const sample = @import("sample.zig");
const draw3 = @import("draw.zig");

pub const Mat4 = camera.Mat4;
pub const identity = camera.identity;
pub const apply = camera.apply;
pub const mul = camera.mul;
pub const lookAt = camera.lookAt;
pub const perspective = camera.perspective;
pub const project = camera.project;

pub const Vertex = raster.Vertex;
pub const Cull = raster.Cull;
pub const Fragment = raster.Fragment;
pub const rasterize = raster.rasterize;

pub const Filter = sample.Filter;
pub const Wrap = sample.Wrap;
pub const Sampler = sample.Sampler;

pub const Options = draw3.Options;
pub const Error = draw3.Error;
pub const drawTriangles = draw3.drawTriangles;

test {
    _ = camera;
    _ = @import("_test/raster.zig");
    _ = @import("sample.zig");
}
