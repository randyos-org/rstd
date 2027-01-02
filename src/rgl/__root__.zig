const image = @import("image.zig");
pub const Image = image.Image;
pub const RgbaImage = image.RgbaImage;
pub const Surface = @import("Surface.zig");
pub const blur = @import("blur.zig");
pub const codecs = @import("codecs/__root__.zig");
pub const color = @import("color/__root__.zig");
pub const draw = @import("draw.zig");
pub const drawlist = @import("drawlist/__root__.zig");
pub const geometry = @import("geometry.zig");
pub const pack = @import("pack.zig");
pub const rect = @import("rect.zig");
pub const shaders = @import("shaders/__root__.zig");
pub const render = @import("render.zig");
pub const renderdoc = @import("renderdoc.zig");
pub const font = @import("font/__root__.zig");
pub const sw = @import("sw.zig");
/// SVG files read as glyph outlines (rstd N323).
pub const svg = @import("svg/__root__.zig");
pub const three = @import("three/__root__.zig");
pub const vulkan = @import("vulkan/__root__.zig");

const rstd = @import("rstd");
const zigstd = rstd.zigstd;

test {
    // Not here: shaders (its @embedFiles exist only with -Dvulkan=true; its
    // layout has none),
    // vulkan.gpu (needs the vulkan-zig bindings, below) and renderdoc
    // (conditionally included).
    // shaderlib's math has no @embedFile: its GLSL names are tested here
    _ = @import("shaders/lib/math.zig");
    zigstd.testRefAllDecls(image);
    zigstd.testRefAllDecls(Surface);
    zigstd.testRefAllDecls(blur);
    zigstd.testRefAllDecls(codecs);
    zigstd.testRefAllDecls(color);
    zigstd.testRefAllDecls(draw);
    zigstd.testRefAllDecls(drawlist);
    zigstd.testRefAllDecls(geometry);
    zigstd.testRefAllDecls(pack);
    zigstd.testRefAllDecls(rect);
    _ = rect;
    zigstd.testRefAllDecls(render);
    zigstd.testRefAllDecls(font);
    zigstd.testRefAllDecls(sw);
    zigstd.testRefAllDecls(svg);
    zigstd.testRefAllDecls(three);
    _ = three;
    zigstd.testRefAllDecls(vulkan);
    zigstd.testRefAllDecls(shaders.layout);

    // with -Dvulkan=true, type-check gpu.zig too (no GPU needed)
    const rstd_options = @import("rstd_options");
    if (rstd_options.has_vulkan) {
        zigstd.testRefAllDecls(vulkan.gpu);
    }
}
