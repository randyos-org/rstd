//! A CFF font at one size: FreeType 2.14.3's scale for it
//! (`FT_Request_Metrics`, `metrics.x_scale` and `y_scale`), and a CFF2
//! font's instance.

const rstd = @import("rstd");
const fixed = rstd.rgl.font.hint.fixed;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const CffTable = @import("../../sfnt/tables/cff/CffTable.zig");
const vary = rstd.rgl.font.hint.vary;

const Instance = @This();

pub const Error = error{ NotCff, InvalidPpem };

sfnt: *const Sfnt,
cff: CffTable,
/// Font units to 26.6 pixels, 16.16.
scale: i32,
/// A CFF2 font's instance; null for its default.
blend: ?*const vary.Blend = null,

pub fn init(sfnt: *const Sfnt, ppem: u16) Error!Instance {
    return initSize(sfnt, @as(u32, ppem) << 6);
}

/// At `size`, 26.6 pixels per em at 72 dpi, unrounded: the CFF driver
/// scales by the size asked (`cffobjs.c` `cff_size_request`).
pub fn initSize(sfnt: *const Sfnt, size: u32) Error!Instance {
    const cff = sfnt.cffOutlines() orelse return error.NotCff;
    const head = sfnt.head orelse return error.NotCff;
    _ = fixed.ppemOf(size) orelse return error.InvalidPpem;
    return .{ .sfnt = sfnt, .cff = cff, .scale = fixed.div(@intCast(size), head.unitsPerEm()) };
}
