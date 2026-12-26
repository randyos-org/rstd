//! What the CodeView converter takes: the compilation units with their
//! symbols and C13 line info, the image's sections, the type streams, and
//! what to make. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.h` (`CV2R_ConvertParams` and the
//! types it holds) at d33d0a49 (MIT; Epic Games Tools).

const codeview = @import("../../../codeview/__root__.zig");
const pdb = @import("../../../pdb/__root__.zig");
const format = @import("../../format.zig");
const model = @import("../../make/model.zig");
const Frames = @import("../frames.zig").Frames;

/// `CV2R_CompUnit`; `c13` is null for the global symbol stream, and
/// `c13_external_strings`, when set, is the string block C13 file
/// checksums name into.
pub const CompUnit = struct {
    obj_name: []const u8 = "",
    group_name: []const u8 = "",
    ranges: model.Rng1U64ChunkList = .{},
    sym: codeview.SymbolStream,
    c13: ?codeview.C13Stream = null,
    c13_external_strings: ?[]const u8 = null,
};

/// `CV2R_Section`.
pub const Section = struct {
    name: []const u8 = "",
    flags: u32 = 0,
    voff: u64 = 0,
    vsize: u64 = 0,
    foff: u64 = 0,
    fsize: u64 = 0,
};

/// `CV2R_CompUnitContribution`.
pub const Contribution = pdb.dbi.Contribution;

/// `CV2R_LeafStream`: a TPI or IPI's leaves and the type indices they
/// hold, `itype_first` up to `itype_opl`.
pub const LeafStream = struct {
    stream: codeview.LeafStream = .{ .data = "", .offsets = &.{}, .align_to = 1 },
    itype_first: codeview.TypeId = 0,
    itype_opl: codeview.TypeId = 0,

    /// `cv2r_leaf_stream_bind`: null where the stream does not hold
    /// exactly the indices from `first` up to `opl`.
    pub fn bind(stream: codeview.LeafStream, first: codeview.TypeId, opl: codeview.TypeId) ?LeafStream {
        if (opl < first or stream.count() != @as(u64, opl) - first) return null;
        return .{ .stream = stream, .itype_first = first, .itype_opl = opl };
    }

    /// `cv2r_leaf_rec_range`: where leaf `id` is, zero for one out of
    /// range.
    pub fn recRange(leaf: *const LeafStream, id: codeview.TypeId) codeview.parse.RecRange {
        if (id < leaf.itype_first or id >= leaf.itype_opl) return .{};
        return leaf.stream.recRange(id - leaf.itype_first);
    }
};

/// `CV2R_ConvertParams`. The reference's string table and IPI hash are
/// left out: the conversion reads neither.
pub const ConvertParams = struct {
    exe_name: []const u8 = "",
    exe_data: []const u8 = "",
    guid: format.Guid = .{},
    comp_units: []const CompUnit = &.{},
    /// In the order DBI lists them.
    comp_unit_contributions: []const Contribution = &.{},
    sections: []const Section = &.{},
    tpi_leaf: LeafStream = .{},
    ipi_leaf: LeafStream = .{},
    tpi_hash: pdb.TpiHash = .{},
    subset_flags: model.SubsetFlags = model.subset_flag_all,
    deterministic: bool = false,
    /// Keep a link name only where the name is empty.
    single_symbol_name: bool = false,
    /// The reference's build title, stored unless `deterministic`.
    producer_name: []const u8 = "",
    /// Threads the conversion may run on; 1 runs it on the caller's.
    thread_count: usize = 1,
    /// The frame data of a 32-bit program; the reference has none.
    frames: Frames = .{},
};
