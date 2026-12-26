//! Reading PE images as a debugger needs them: the headers and sections,
//! the data directories, the debug directory's CodeView record (the PDB's
//! path, GUID and age), `.pdata` and its unwind codes, exports, TLS and the
//! entry point. Ported from the reading parts of the RAD Debugger's `pe`
//! and `coff` layers at d33d0a49 (MIT; Epic Games Tools), on `std.coff`'s
//! structures.

pub const format = @import("format.zig");
pub const coff = @import("coff.zig");
pub const BinInfo = @import("BinInfo.zig");
pub const debug_dir = @import("debug_dir.zig");
pub const exports = @import("exports.zig");
pub const loaded = @import("loaded.zig");
pub const tls = @import("tls.zig");
pub const pdata = @import("pdata.zig");
pub const symbols = @import("symbols.zig");
pub const unwind_codes = @import("unwind_codes.zig");

pub const DataDirectoryIndex = format.DataDirectoryIndex;
pub const Guid = format.Guid;
pub const CodeView = debug_dir.CodeView;
pub const DebugInfo = debug_dir.DebugInfo;
pub const debugInfos = debug_dir.debugInfos;
pub const exportsFromData = exports.exportsFromData;
pub const tlsFromData = tls.tlsFromData;
pub const entryPointNames = pdata.entryPointNames;

test {
    _ = format;
    _ = coff;
    _ = BinInfo;
    _ = debug_dir;
    _ = exports;
    _ = loaded;
    _ = tls;
    _ = pdata;
    _ = symbols;
    _ = unwind_codes;
    _ = @import("_test/pe.zig");
    _ = @import("_test/loaded.zig");
}
