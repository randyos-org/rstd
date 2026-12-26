//! The RDI maker: a converter builds units, source files, line tables,
//! types, symbols and scopes with these types and helpers, bakes them into
//! sections, optionally packs those, and writes the file. Ported from the
//! RAD Debugger's `lib_rdi_make/rdi_make.h`, `lib_rdi_make/rdi_make.c`,
//! `rdi_make/rdi_make_local.h` and `rdi_make/rdi_make_local.c` at d33d0a49
//! (MIT; Epic Games Tools). Builders allocate from an arena and free
//! nothing; elements refer to each other by pointer until baked.

pub const chunk_list = @import("chunk_list.zig");
pub const model = @import("model.zig");
pub const building = @import("building.zig");
pub const bytecode = @import("bytecode.zig");
pub const data_model = @import("data_model.zig");
pub const type_layout = @import("type_layout.zig");
pub const sorting = @import("sorting.zig");
pub const strings = @import("strings.zig");
pub const idx_runs = @import("idx_runs.zig");
pub const names = @import("names.zig");
pub const paths = @import("paths.zig");
pub const sections = @import("sections.zig");
pub const lanes = @import("lanes.zig");
pub const baking = @import("bake.zig");
pub const compression = @import("compress.zig");
pub const loose = @import("loose.zig");

pub const ChunkList = chunk_list.ChunkList;
pub const idxOf = chunk_list.idxOf;
pub const Subset = model.Subset;
pub const SubsetFlags = model.SubsetFlags;
pub const subset_flag_name_maps = model.subset_flag_name_maps;
pub const subset_flag_all = model.subset_flag_all;
pub const Rng1U64 = model.Rng1U64;
pub const TopLevelInfo = model.TopLevelInfo;
pub const BinarySection = model.BinarySection;
pub const SrcFile = model.SrcFile;
pub const LineSequence = model.LineSequence;
pub const LineTable = model.LineTable;
pub const Namespace = model.Namespace;
pub const DataModel = model.DataModel;
pub const Type = model.Type;
pub const Udt = model.Udt;
pub const UdtMember = model.UdtMember;
pub const UdtEnumVal = model.UdtEnumVal;
pub const EvalBytecode = model.EvalBytecode;
pub const Location = model.Location;
pub const LocationCase = model.LocationCase;
pub const Symbol = model.Symbol;
pub const InlineSite = model.InlineSite;
pub const Scope = model.Scope;
pub const Unit = model.Unit;
pub const BakeParams = model.BakeParams;
pub const CallSite = model.CallSite;
pub const CallSiteValue = model.CallSiteValue;
pub const SerializedSection = sections.SerializedSection;
pub const SerializedSectionBundle = sections.SerializedSectionBundle;
pub const BakeResults = sections.BakeResults;
pub const BakeError = baking.BakeError;
pub const bake = baking.bake;
pub const compress = compression.compress;
pub const fileBlobs = sections.fileBlobs;
pub const fileBytes = sections.fileBytes;
pub const looseFromRdi = loose.looseFromRdi;
pub const makeTopLevelInfo = loose.makeTopLevelInfo;

test {
    _ = chunk_list;
    _ = model;
    _ = building;
    _ = bytecode;
    _ = data_model;
    _ = type_layout;
    _ = sorting;
    _ = strings;
    _ = idx_runs;
    _ = names;
    _ = paths;
    _ = sections;
    _ = lanes;
    _ = baking;
    _ = compression;
    _ = loose;
    _ = @import("_test/make.zig");
}
