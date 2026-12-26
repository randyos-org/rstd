//! sfnt tables as views: each table's `table_data` borrows the parent Sfnt's
//! `font_data`, and every accessor reads its big-endian field from those bytes
//! on each call; nothing is copied or allocated. The `extern struct` headers
//! are schemas for `@offsetOf` and `@sizeOf` only, never instantiated.

pub const general = @import("general.zig");
pub const HeadTable = @import("head.zig").HeadTable;
pub const MaxpTable = @import("maxp.zig").MaxpTable;
pub const HheaTable = @import("hhea.zig").HheaTable;
pub const HmtxTable = @import("hmtx.zig").HmtxTable;
pub const LocaTable = @import("loca.zig").LocaTable;
pub const NameTable = @import("name.zig").NameTable;
pub const PostTable = @import("post.zig").PostTable;
pub const KernTable = @import("kern.zig").KernTable;
pub const KernSubtable = @import("kern.zig").KernSubtable;
pub const Os2Table = @import("os2.zig").Os2Table;
pub const FvarTable = @import("fvar.zig").FvarTable;
pub const AvarTable = @import("avar.zig").AvarTable;
pub const GvarTable = @import("gvar.zig").GvarTable;
/// A glyph's `gvar` deltas at normalized coordinates.
pub const gvar_deltas = @import("gvar_deltas.zig");
pub const CvarTable = @import("cvar.zig").CvarTable;
pub const HvarTable = @import("hvar.zig").HvarTable;
/// An Item Variation Store's delta at normalized coordinates.
pub const ivs_delta = @import("ivs_delta.zig");
pub const VvarTable = @import("vvar.zig").VvarTable;
pub const MvarTable = @import("mvar.zig").MvarTable;
pub const StatTable = @import("stat.zig").StatTable;

const cff = @import("cff/__root__.zig");
pub const CffTable = cff.CffTable;
pub const cff2 = cff.cff2;
pub const CffError = cff.CffError;
pub const CharstringError = cff.CharstringError;

const gpos = @import("gpos/__root__.zig");
pub const GposTable = gpos.GposTable;

/// `GSUB`'s ligatures.
pub const GsubTable = @import("gsub/GsubTable.zig");

const colr = @import("colr/__root__.zig");
pub const ColrTable = colr.ColrTable;
/// `COLR`'s paints as plain data.
pub const paint = colr.paint;
pub const CpalTable = @import("cpal.zig").CpalTable;

const glyf = @import("glyf/__root__.zig");
pub const GlyfTable = glyf.GlyfTable;

const cmap = @import("cmap/__root__.zig");
pub const CmapTable = cmap.CmapTable;
pub const CmapSubtable = cmap.CmapSubtable;
pub const CmapEncRecord = cmap.EncRecord;

test {
    const zigstd = @import("../../../../zigstd.zig");
    zigstd.testRefAllDecls(@This());
    zigstd.testRefAllDecls(cff);
    zigstd.testRefAllDecls(gpos);
    zigstd.testRefAllDecls(colr);
    zigstd.testRefAllDecls(glyf);
    zigstd.testRefAllDecls(cmap);
}
