//! The font cache: fonts opened by path or from memory, their metrics at a
//! size, and strings laid out as runs of glyphs on `GlyphCache` pages that
//! a draw list draws as rectangles. `sfnt`, `hint` and `render` read and
//! rasterize the fonts in place of the reference's font provider. A port
//! of the RAD Debugger's `src/font_cache`, commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const types = @import("types.zig");
const run = @import("run.zig");
const composite = @import("composite.zig");

pub const Cache = @import("Cache.zig");
pub const Face = @import("Face.zig");

pub const Tag = types.Tag;
pub const RasterFlags = types.RasterFlags;
pub const Piece = types.Piece;
pub const Run = types.Run;
pub const Metrics = types.Metrics;
pub const emPixels = types.emPixels;
pub const decode = run.decode;
pub const Mapping = composite.Mapping;

pub const OpenError = Cache.OpenError;
pub const Error = Cache.Error;
pub const CompositeError = composite.Error;

test {
    _ = @import("_test/cache.zig");
    _ = @import("_test/measure.zig");
    _ = @import("_test/hinting.zig");
    _ = @import("_test/composite.zig");
}
