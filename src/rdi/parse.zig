//! Reading an RDI file in place: its header, its section table, and each
//! section's elements, read unaligned from the file's bytes. Ported from
//! the RAD Debugger's `lib_rdi/rdi_parse.h` and `lib_rdi/rdi_parse.c` at
//! d33d0a49 (MIT; Epic Games Tools).
//!
//! As in the reference, a missing section reads as one zero element (its
//! "nil"), and an index past a table's end reads its element 0, so that
//! lookups on a partial or damaged file give empty results, not errors.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const decompress_ = @import("decompress.zig");
const lines = @import("lines.zig");
const lookup = @import("lookup.zig");

const SectionKind = format.SectionKind;
const Section = format.Section;
const Header = format.Header;

/// `RDI_ParseStatus`, but for `Good`.
pub const ParseError = error{
    /// `HeaderDoesNotMatch`: too short for a header, or not RDI.
    WrongMagic,
    /// `UnsupportedVersionNumber`.
    UnknownVersion,
    /// `InvalidDataSecionLayout`: the section table, or a section being
    /// unpacked, runs past the end.
    SectionPastEnd,
};

/// The largest element of any section; what a missing section reads as
/// (`rdi_nil_element_union`).
const nil_element: [64]u8 = @splat(0);

/// Elements of type `T` laid out from the start of `data`, read unaligned.
pub fn View(comptime T: type) type {
    return struct {
        const Self = @This();

        data: []const u8 = "",
        len: u64 = 0,

        /// Element `i`; zero past the end.
        pub fn get(v: Self, i: u64) T {
            if (i >= v.len) return std.mem.zeroes(T);
            return bytes.readAt(T, v.data, i * @sizeOf(T)) orelse std.mem.zeroes(T);
        }

        /// Element `i`, or element 0 past the end, as the reference's
        /// `rdi_element_from_name_idx` does.
        pub fn at(v: Self, i: u64) T {
            return v.get(if (i < v.len) i else 0);
        }

        /// The elements `[first, first + n)`, clamped to the view.
        pub fn sub(v: Self, first: u64, n: u64) Self {
            const lo = @min(first, v.len);
            const hi = lo + @min(n, v.len - lo);
            return .{ .data = v.data[@intCast(lo * @sizeOf(T))..], .len = hi - lo };
        }
    };
}

/// A section's resident bytes and how they are encoded.
pub const RawData = struct {
    data: []const u8,
    encoding: format.SectionEncoding,
};

/// `RDI_Parsed`: the file's bytes and where its section table is.
pub const Parsed = struct {
    raw_data: []const u8 = "",
    sections_off: u64 = 0,
    sections_count: u64 = 0,

    /// The section table's entry `idx`, zero past its end.
    pub fn section(p: *const Parsed, idx: u64) Section {
        if (idx >= p.sections_count) return .{};
        return bytes.readAt(Section, p.raw_data, p.sections_off + idx * @sizeOf(Section)) orelse .{};
    }

    /// `rdi_section_raw_data_from_kind`: a section's resident bytes, or
    /// the nil element where it is missing, empty or past the end.
    pub fn sectionRawData(p: *const Parsed, kind: SectionKind) RawData {
        const nil: RawData = .{ .data = nil_element[0..@min(format.elementSize(kind), nil_element.len)], .encoding = .unpacked };
        const k = @backingInt(kind);
        if (k >= p.sections_count) return nil;
        const sec = p.section(k);
        const resident = if (sec.encoding == .unpacked) sec.unpacked_size else sec.encoded_size;
        if (resident == 0 or sec.off > p.raw_data.len or resident > p.raw_data.len - sec.off) return nil;
        return .{ .data = p.raw_data[@intCast(sec.off)..][0..@intCast(resident)], .encoding = sec.encoding };
    }

    /// `rdi_table_from_name`: a section's elements; none where the section
    /// is still packed.
    pub fn table(p: *const Parsed, comptime kind: SectionKind) View(format.ElementType(kind)) {
        const raw = p.sectionRawData(kind);
        if (raw.encoding != .unpacked) return .{};
        return .{ .data = raw.data, .len = raw.data.len / format.elementSize(kind) };
    }

    /// `rdi_element_from_name_idx`.
    pub fn element(p: *const Parsed, comptime kind: SectionKind, idx: u64) format.ElementType(kind) {
        return p.table(kind).at(idx);
    }

    /// `rdi_has_compressed_sections`.
    pub fn hasCompressedSections(p: *const Parsed) bool {
        for (0..@intCast(p.sections_count)) |i| {
            if (p.section(i).encoding != .unpacked) return true;
        }
        return false;
    }

    /// `rdi_string_from_idx`: the string at `idx` in the string table.
    pub fn stringFromIdx(p: *const Parsed, idx: u32) []const u8 {
        const offs = p.table(.string_table);
        if (idx >= offs.len or offs.len <= 1) return "";
        const data = p.table(.string_data);
        const off_raw: u64 = offs.get(idx);
        const opl_raw: u64 = if (@as(u64, idx) + 1 < offs.len) offs.get(@as(u64, idx) + 1) else data.len;
        const opl = @min(opl_raw, data.len);
        const off = @min(off_raw, opl);
        return data.data[@intCast(off)..@intCast(opl)];
    }

    /// `rdi_idx_run_from_first_count`: `count` indices from `first` in the
    /// index runs, clamped to them.
    pub fn idxRunFromFirstCount(p: *const Parsed, first: u32, count: u32) View(u32) {
        return p.table(.index_runs).sub(first, count);
    }

    pub const decompressedSize = decompress_.decompressedSize;
    pub const decompressInto = decompress_.decompressInto;
    pub const decompressAlloc = decompress_.decompressAlloc;

    pub const lineTable = lines.parsedFromLineTable;
    pub const sourceLineMap = lines.parsedFromSourceLineMap;
    pub const vmapIdxFromSectionKindVoff = lines.vmapIdxFromSectionKindVoff;

    pub const nameMap = lookup.parsedFromNameMap;
    pub const nameMapLookup = lookup.nameMapLookup;
    pub const matchesFromMapNode = lookup.matchesFromMapNode;
    pub const procedureFromName = lookup.procedureFromName;
    pub const nameFromProcedure = lookup.nameFromProcedure;
    pub const rootScopeFromProcedure = lookup.rootScopeFromProcedure;
    pub const containerUdtFromProcedure = lookup.containerUdtFromProcedure;
    pub const containerScopeFromProcedure = lookup.containerScopeFromProcedure;
    pub const firstVoffFromProcedure = lookup.firstVoffFromProcedure;
    pub const oplVoffFromProcedure = lookup.oplVoffFromProcedure;
    pub const procedureFromVoff = lookup.procedureFromVoff;
    pub const firstVoffFromScope = lookup.firstVoffFromScope;
    pub const oplVoffFromScope = lookup.oplVoffFromScope;
    pub const scopeIdxFromVoff = lookup.scopeIdxFromVoff;
    pub const scopeFromVoff = lookup.scopeFromVoff;
    pub const parentFromScope = lookup.parentFromScope;
    pub const procedureFromScope = lookup.procedureFromScope;
    pub const inlineSiteFromScope = lookup.inlineSiteFromScope;
    pub const globalVariableFromVoff = lookup.globalVariableFromVoff;
    pub const locationFromLocationVoff = lookup.locationFromLocationVoff;
    pub const unitIdxFromVoff = lookup.unitIdxFromVoff;
    pub const unitFromVoff = lookup.unitFromVoff;
    pub const lineTableFromUnit = lookup.lineTableFromUnit;
    pub const lineFromVoff = lookup.lineFromVoff;
    pub const lineFromLineTableVoff = lookup.lineFromLineTableVoff;
    pub const sourceFileFromLine = lookup.sourceFileFromLine;
    pub const sourceFileIdxFromNormalPath = lookup.sourceFileIdxFromNormalPath;
    pub const sourceFileFromNormalPath = lookup.sourceFileFromNormalPath;
    pub const normalPathFromSourceFile = lookup.normalPathFromSourceFile;
    pub const filePathNodeFromSourceFile = lookup.filePathNodeFromSourceFile;
    pub const sourceLineMapFromSourceFile = lookup.sourceLineMapFromSourceFile;
    pub const firstVoffFromSourceFileLineNum = lookup.firstVoffFromSourceFileLineNum;
    pub const firstVoffFromSourceLineMapNum = lookup.firstVoffFromSourceLineMapNum;
    pub const parentFromFilePathNode = lookup.parentFromFilePathNode;
    pub const nameFromFilePathNode = lookup.nameFromFilePathNode;
};

/// `rdi_parse`: the header and section table of `data`, which the result
/// points into.
pub fn parse(data: []const u8) ParseError!Parsed {
    const hdr = bytes.readAt(Header, data, 0) orelse return error.WrongMagic;
    if (hdr.magic != format.magic) return error.WrongMagic;
    if (hdr.encoding_version != format.encoding_version) return error.UnknownVersion;
    const table_size = @as(u64, hdr.data_section_count) * @sizeOf(Section);
    if (hdr.data_section_off < @sizeOf(Header) or hdr.data_section_off > data.len or table_size > data.len - hdr.data_section_off) {
        return error.SectionPastEnd;
    }
    return .{ .raw_data = data, .sections_off = hdr.data_section_off, .sections_count = hdr.data_section_count };
}
