//! The part of PDB that hot reload reads: the MSF container and its
//! streams, the fixed streams' numbers, and the info stream with its named
//! streams and features (the GUID and age a PDB shares with its image).
//! Ported from the reading parts of the RAD Debugger's `msf` and `pdb`
//! layers at d33d0a49 (MIT; Epic Games Tools), on `std.pdb`'s structures.
//! The rest of PDB, which only a debugger reads, is not here.

pub const msf = @import("msf.zig");
pub const format = @import("format.zig");
pub const hash = @import("hash.zig");
pub const info = @import("info.zig");

pub const FixedStream = format.FixedStream;
pub const Info = info.Info;
pub const Strtbl = info.Strtbl;

test {
    _ = msf;
    _ = format;
    _ = hash;
    _ = info;
    _ = @import("_test/pdb.zig");
}
