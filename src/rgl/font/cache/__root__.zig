//! The font cache: fonts opened by path or from memory, their metrics at a
//! size, and strings laid out as runs of glyphs on `GlyphCache` pages that
//! a draw list draws as rectangles. `sfnt`, `hint` and `render` read and
//! rasterize the fonts in place of the reference's font provider. A port
//! of the RAD Debugger's `src/font_cache`, commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const types = @import("types.zig");

pub const Cache = @import("Cache.zig");
pub const Face = @import("Face.zig");
pub const feature_settings = @import("feature_settings.zig");

pub const Tag = types.Tag;
pub const RasterFlags = types.RasterFlags;
pub const Context = types.Context;
pub const Piece = types.Piece;
pub const Run = types.Run;
pub const Metrics = types.Metrics;
pub const Place = @import("measure.zig").Place;
pub const emPixels = types.emPixels;
const rstd = @import("rstd");
pub const decode = rstd.rgl.font.shape.utf8.decode;

pub const OpenError = Cache.OpenError;
pub const Error = Cache.Error;

test {
    _ = @import("_test/cache.zig");
    _ = @import("_test/fallback.zig");
    _ = @import("_test/measure.zig");
    _ = @import("_test/hinting.zig");
    _ = @import("_test/sequence.zig");
    _ = @import("_test/alternates.zig");
    _ = @import("_test/feature_settings.zig");
    _ = @import("_test/advance.zig");
    _ = @import("_test/marks.zig");
}
