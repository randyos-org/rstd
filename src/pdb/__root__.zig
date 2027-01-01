//! Reading PDB files: the MSF container, the info stream with its named
//! streams and features, and the string table (`debug.pdb`'s), DBI with its compilation units,
//! section contributions and section headers, TPI and IPI with their hash
//! chains, the global and public symbol indices, the frame data of x86 code,
//! and the lookups by name that read CodeView records (`rstd.codeview`). Ported from the
//! reading parts of the RAD Debugger's `msf` and `pdb` layers at d33d0a49
//! (MIT; Epic Games Tools), on `std.pdb`'s structures.

pub const msf = @import("../debug/pdb/msf.zig");
pub const format = @import("../debug/pdb/format.zig");
pub const hash = @import("../debug/pdb/hash.zig");
pub const info = @import("../debug/pdb/info.zig");
pub const dbi = @import("dbi.zig");
pub const tpi = @import("tpi.zig");
pub const gsi = @import("gsi.zig");
pub const names = @import("names.zig");
pub const frame_data = @import("frame_data.zig");

pub const FixedStream = format.FixedStream;
pub const Info = info.Info;
pub const Strtbl = info.Strtbl;
pub const Dbi = dbi.Dbi;
pub const CompUnit = dbi.CompUnit;
pub const Tpi = tpi.Tpi;
pub const TpiHash = tpi.TpiHash;
pub const Gsi = gsi.Gsi;
pub const symbolName = names.symbolName;
pub const itypesFromName = names.itypesFromName;
pub const firstItypeFromName = names.firstItypeFromName;

test {
    _ = dbi;
    _ = tpi;
    _ = gsi;
    _ = names;
    _ = frame_data;
    _ = @import("_test/frame_data.zig");
    _ = @import("_test/pdb.zig");
}
