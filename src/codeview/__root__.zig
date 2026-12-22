//! CodeView, the debug records of a PDB: symbols, types and ids, and the
//! C13 line information. A port of the RAD Debugger's readers of
//! `codeview` (`codeview.h`, `codeview.c`, `codeview_parse.h`,
//! `codeview_parse.c` and the tables of `codeview.mdesk`) at d33d0a49 (MIT;
//! Epic Games Tools); not its merging and writing, which are its linker's.

pub const kinds = @import("kinds.zig");
pub const sym = @import("sym.zig");
pub const leaf = @import("leaf.zig");
pub const regs_x64 = @import("regs_x64.zig");
pub const regs_x64_info = @import("regs_x64_info.zig");
pub const info = @import("info.zig");
pub const parse = @import("parse.zig");
pub const c13 = @import("c13.zig");
pub const c13_stream = @import("c13_stream.zig");
pub const inline_site = @import("inline_site.zig");

pub const SymKind = @import("sym_kind.zig").SymKind;
pub const LeafKind = @import("leaf_kind.zig").LeafKind;
pub const TypeIndex = kinds.TypeIndex;
pub const TypeId = kinds.TypeId;
pub const ItemId = kinds.ItemId;
pub const Arch = kinds.Arch;
pub const BasicType = kinds.BasicType;
pub const X64Reg = regs_x64.X64Reg;
pub const x64RegInfo = regs_x64_info.x64RegInfo;

pub const Symbol = parse.Symbol;
pub const Leaf = parse.Leaf;
pub const Record = parse.Record;
pub const Numeric = parse.Numeric;
pub const RecIter = parse.RecIter;
pub const FieldIter = parse.FieldIter;
pub const LeafStream = parse.LeafStream;
pub const SymbolStream = parse.SymbolStream;
pub const readNumeric = parse.readNumeric;
pub const readRecord = parse.readRecord;
pub const nameFromSymbol = info.nameFromSymbol;

pub const C13Stream = c13_stream.Stream;
pub const LineArray = c13_stream.LineArray;
pub const InlineSiteDecoder = inline_site.Decoder;

test {
    _ = @import("_test/codeview.zig");
}
