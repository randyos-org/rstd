pub const rasterize = @import("rasterize.zig");
pub const tessellate = @import("tessellate.zig");
pub const bounds = @import("bounds.zig");
pub const atlas = @import("atlas.zig");
pub const layout = @import("layout.zig");
pub const GlyphCache = @import("GlyphCache.zig");
pub const hinted = @import("hinted.zig");
pub const coverage = @import("coverage.zig");
/// Glyphs drawn in colors (`COLR`).
pub const color = @import("color/__root__.zig");
pub const sample = @import("sample.zig");

const rstd = @import("rstd");
const zigstd = rstd.zigstd;

test {
    zigstd.testRefAllDecls(@This());
    _ = @import("_test/hinted.zig");
    _ = @import("_test/coverage.zig");
    _ = color;
}
