//! The RDI format's header, sections and records, as laid out in the file.
//! Ported from the RAD Debugger's `lib_rdi/rdi.h` and `lib_rdi/rdi.c`,
//! which its metagen writes from the tables of `rdi/rdi.mdesk`, at
//! d33d0a49 (MIT; Epic Games Tools); written out here by hand as plain data.

const std = @import("std");
const types = @import("types.zig");

/// "raddbg\0\0" (`RDI_MAGIC_CONSTANT`).
pub const magic: u64 = 0x0000676264646172;
/// `RDI_ENCODING_VERSION`.
pub const encoding_version: u32 = 27;
/// `RDI_BYTE_SHUFFLE_BLOCK_SIZE`.
pub const byte_shuffle_block_size = 8192;

/// `RDI_SectionKind`. Non-exhaustive: a newer file may have more.
pub const SectionKind = enum(u32) {
    null = 0x00,
    top_level_info = 0x01,
    string_data = 0x02,
    string_table = 0x03,
    index_runs = 0x04,
    binary_sections = 0x05,
    file_path_nodes = 0x06,
    source_files = 0x07,
    line_tables = 0x08,
    line_info_voffs = 0x09,
    line_info_lines = 0x0A,
    line_info_columns = 0x0B,
    source_line_maps = 0x0C,
    source_line_map_numbers = 0x0D,
    source_line_map_ranges = 0x0E,
    source_line_map_voffs = 0x0F,
    units = 0x10,
    unit_vmap = 0x11,
    namespaces = 0x12,
    type_nodes = 0x13,
    udts = 0x14,
    members = 0x15,
    enum_members = 0x16,
    scopes = 0x17,
    scope_voff_data = 0x18,
    scope_vmap = 0x19,
    inline_sites = 0x1A,
    global_variables = 0x1B,
    global_vmap = 0x1C,
    thread_variables = 0x1D,
    constants = 0x1E,
    procedures = 0x1F,
    local_variables = 0x20,
    locations_bytecode_data = 0x21,
    locations_constant_data = 0x22,
    locations_set_elements = 0x23,
    md5_checksums = 0x24,
    sha1_checksums = 0x25,
    sha256_checksums = 0x26,
    timestamps = 0x27,
    name_maps = 0x28,
    name_map_buckets = 0x29,
    name_map_nodes = 0x2A,
    _,

    /// `RDI_SectionKind_COUNT`.
    pub const count = 0x2B;

    /// The name the reference's X-list gives it ("TopLevelInfo"); null past
    /// the known kinds.
    pub fn name(k: SectionKind) ?[]const u8 {
        const i = @backingInt(k);
        return if (i < count) section_kind_names[i] else null;
    }
};

/// The section kinds' names as `RDI_SectionKind_XList` spells them.
const section_kind_names = [SectionKind.count][]const u8{
    "NULL",           "TopLevelInfo",          "StringData",            "StringTable",
    "IndexRuns",      "BinarySections",        "FilePathNodes",         "SourceFiles",
    "LineTables",     "LineInfoVOffs",         "LineInfoLines",         "LineInfoColumns",
    "SourceLineMaps", "SourceLineMapNumbers",  "SourceLineMapRanges",   "SourceLineMapVOffs",
    "Units",          "UnitVMap",              "Namespaces",            "TypeNodes",
    "UDTs",           "Members",               "EnumMembers",           "Scopes",
    "ScopeVOffData",  "ScopeVMap",             "InlineSites",           "GlobalVariables",
    "GlobalVMap",     "ThreadVariables",       "Constants",             "Procedures",
    "LocalVariables", "LocationsBytecodeData", "LocationsConstantData", "LocationsSetElements",
    "MD5Checksums",   "SHA1Checksums",         "SHA256Checksums",       "Timestamps",
    "NameMaps",       "NameMapBuckets",        "NameMapNodes",
};

/// `RDI_SectionEncoding`.
pub const SectionEncoding = enum(u32) {
    unpacked = 0,
    lzb = 1,
    zstd = 2,
    _,
};

/// `RDI_Arch`.
pub const Arch = enum(u32) {
    null = 0,
    x64 = 1,
    x86 = 2,
    _,

    /// The X-list's name ("X64"); null for an unknown value.
    pub fn name(a: Arch) ?[]const u8 {
        return switch (a) {
            .null => "NULL",
            .x64 => "X64",
            .x86 => "X86",
            _ => null,
        };
    }

    /// `rdi_addr_size_from_arch`.
    pub fn addrSize(a: Arch) u32 {
        return switch (a) {
            .x64 => 8,
            .x86 => 4,
            else => 0,
        };
    }
};

/// `RDI_BinarySectionFlags`.
pub const BinarySectionFlags = struct {
    pub const read: u32 = 1 << 0;
    pub const write: u32 = 1 << 1;
    pub const execute: u32 = 1 << 2;
    /// The flags in `RDI_BinarySectionFlags_XList` order, with their names.
    pub const names = [_]struct { u32, []const u8 }{ .{ read, "Read" }, .{ write, "Write" }, .{ execute, "Execute" } };
};

/// `RDI_ChecksumKind`.
pub const ChecksumKind = enum(u32) {
    null = 0,
    md5 = 1,
    sha1 = 2,
    sha256 = 3,
    timestamp = 4,
    _,

    pub const count = 5;

    /// The X-list's name ("MD5"); null for an unknown value.
    pub fn name(k: ChecksumKind) ?[]const u8 {
        return switch (k) {
            .null => "NULL",
            .md5 => "MD5",
            .sha1 => "SHA1",
            .sha256 => "SHA256",
            .timestamp => "Timestamp",
            _ => null,
        };
    }

    /// `rdi_section_kind_from_checksum_kind`.
    pub fn sectionKind(k: ChecksumKind) SectionKind {
        return switch (k) {
            .md5 => .md5_checksums,
            .sha1 => .sha1_checksums,
            .sha256 => .sha256_checksums,
            .timestamp => .timestamps,
            else => .null,
        };
    }
};

/// `RDI_Language`.
pub const Language = enum(u32) {
    null = 0,
    c = 1,
    cplusplus = 2,
    masm = 3,
    _,

    pub const count = 4;

    /// The X-list's name ("CPlusPlus"); null for an unknown value.
    pub fn name(l: Language) ?[]const u8 {
        return switch (l) {
            .null => "NULL",
            .c => "C",
            .cplusplus => "CPlusPlus",
            .masm => "Masm",
            _ => null,
        };
    }
};

/// `RDI_ContainerKind`.
pub const ContainerKind = struct {
    pub const null_kind: u8 = 0x0;
    pub const type_kind: u8 = 0x1;
    pub const scope: u8 = 0x2;
    pub const namespace: u8 = 0x3;
};

/// `RDI_ContainerFlags`: the kind in the low bits, and `external`.
pub const ContainerFlags = struct {
    pub const external: u8 = 1 << 7;
    pub const kind_mask: u8 = 0x7f;
};

/// `RDI_SymbolFlags`.
pub const SymbolFlags = struct {
    pub const is_param: u8 = 0x1;
    pub const is_thunk: u8 = 0x2;
};

/// `RDI_NameMapKind`.
pub const NameMapKind = enum(u32) {
    null = 0,
    global_variables = 1,
    thread_variables = 2,
    constants = 3,
    procedures = 4,
    types = 5,
    link_name_procedures = 6,
    normal_source_paths = 7,
    units = 8,
    _,

    pub const count = 9;

    /// The X-list's name ("Procedures"); null for an unknown value.
    pub fn name(k: NameMapKind) ?[]const u8 {
        const i = @backingInt(k);
        return if (i < count) name_map_kind_names[i] else null;
    }
};

const name_map_kind_names = [NameMapKind.count][]const u8{
    "NULL",  "GlobalVariables",    "ThreadVariables",   "Constants", "Procedures",
    "Types", "LinkNameProcedures", "NormalSourcePaths", "Units",
};

/// `RDI_MD5`, `RDI_GUID`: sixteen bytes, aligned as their `u64` view.
pub const Md5 = extern struct { bytes: [16]u8 align(8) = @splat(0) };
pub const Guid = Md5;
/// `RDI_SHA1`.
pub const Sha1 = extern struct { bytes: [20]u8 = @splat(0) };
/// `RDI_SHA256`.
pub const Sha256 = extern struct { bytes: [32]u8 align(8) = @splat(0) };

/// `RDI_Header`.
pub const Header = extern struct {
    magic: u64 = 0,
    encoding_version: u32 = 0,
    data_section_off: u32 = 0,
    data_section_count: u32 = 0,
};

/// `RDI_Section`.
pub const Section = extern struct {
    encoding: SectionEncoding = .unpacked,
    pad: u32 = 0,
    off: u64 = 0,
    encoded_size: u64 = 0,
    unpacked_size: u64 = 0,
};

/// `RDI_VMapEntry`.
pub const VMapEntry = extern struct {
    voff: u64 = 0,
    idx: u64 = 0,
};

/// `RDI_TopLevelInfo`.
pub const TopLevelInfo = extern struct {
    arch: Arch = .null,
    exe_name_string_idx: u32 = 0,
    exe_hash: u64 = 0,
    voff_max: u64 = 0,
    guid: Guid = .{},
    producer_name_string_idx: u32 = 0,
};

/// `RDI_BinarySection`.
pub const BinarySection = extern struct {
    name_string_idx: u32 = 0,
    flags: u32 = 0,
    voff_first: u64 = 0,
    voff_opl: u64 = 0,
    foff_first: u64 = 0,
    foff_opl: u64 = 0,
};

/// `RDI_FilePathNode`.
pub const FilePathNode = extern struct {
    name_string_idx: u32 = 0,
    parent_path_node: u32 = 0,
    first_child: u32 = 0,
    next_sibling: u32 = 0,
    source_file_idx: u32 = 0,
};

/// `RDI_SourceFile`.
pub const SourceFile = extern struct {
    file_path_node_idx: u32 = 0,
    normal_full_path_string_idx: u32 = 0,
    source_line_map_idx: u32 = 0,
    checksum_kind: ChecksumKind = .null,
    checksum_idx: u32 = 0,
};

/// `RDI_Unit`.
pub const Unit = extern struct {
    unit_name_string_idx: u32 = 0,
    compiler_name_string_idx: u32 = 0,
    source_file_path_node: u32 = 0,
    object_file_path_node: u32 = 0,
    archive_file_path_node: u32 = 0,
    build_path_node: u32 = 0,
    language: Language = .null,
    line_table_idx: u32 = 0,
    procedures_first_idx: u32 = 0,
    procedures_count: u32 = 0,
    global_variables_first_idx: u32 = 0,
    global_variables_count: u32 = 0,
    thread_variables_first_idx: u32 = 0,
    thread_variables_count: u32 = 0,
    constants_first_idx: u32 = 0,
    constants_count: u32 = 0,
};

/// `RDI_LineTable`.
pub const LineTable = extern struct {
    voffs_base_idx: u32 = 0,
    lines_base_idx: u32 = 0,
    cols_base_idx: u32 = 0,
    lines_count: u32 = 0,
    cols_count: u32 = 0,
};

/// `RDI_Line`.
pub const Line = extern struct {
    file_idx: u32 = 0,
    line_num: u32 = 0,
};

/// `RDI_Column`.
pub const Column = extern struct {
    col_first: u16 = 0,
    col_opl: u16 = 0,
};

/// `RDI_SourceLineMap`.
pub const SourceLineMap = extern struct {
    line_count: u32 = 0,
    voff_count: u32 = 0,
    line_map_nums_base_idx: u32 = 0,
    line_map_range_base_idx: u32 = 0,
    line_map_voff_base_idx: u32 = 0,
};

/// `RDI_Namespace`.
pub const Namespace = extern struct {
    name_string_idx: u32 = 0,
    container_flags: u8 = 0,
    padding_0: u8 = 0,
    padding_1: u16 = 0,
    container_idx: u32 = 0,
};

/// `RDI_Symbol`: procedures, global, thread and local variables, constants.
pub const Symbol = extern struct {
    name_string_idx: u32 = 0,
    symbol_flags: u8 = 0,
    container_flags: u8 = 0,
    reserved_0: u16 = 0,
    location: u64 = 0,
    container_idx: u32 = 0,
    type_idx: u32 = 0,
    root_scope_idx: u32 = 0,
    link_name_string_idx: u32 = 0,
};

/// `RDI_Scope`.
pub const Scope = extern struct {
    proc_idx: u32 = 0,
    parent_scope_idx: u32 = 0,
    first_child_scope_idx: u32 = 0,
    next_sibling_scope_idx: u32 = 0,
    voff_range_first: u32 = 0,
    voff_range_opl: u32 = 0,
    local_first: u32 = 0,
    local_count: u32 = 0,
    inline_site_idx: u32 = 0,
};

/// `RDI_InlineSite`.
pub const InlineSite = extern struct {
    name_string_idx: u32 = 0,
    type_idx: u32 = 0,
    owner_type_idx: u32 = 0,
    line_table_idx: u32 = 0,
};

/// `RDI_LocationSetElement`.
pub const LocationSetElement = extern struct {
    voff_first: u64 = 0,
    voff_opl: u64 = 0,
    location: u64 = 0,
};

/// `RDI_NameMap`.
pub const NameMap = extern struct {
    bucket_base_idx: u32 = 0,
    node_base_idx: u32 = 0,
    bucket_count: u32 = 0,
    node_count: u32 = 0,
};

/// `RDI_NameMapBucket`.
pub const NameMapBucket = extern struct {
    first_node: u32 = 0,
    node_count: u32 = 0,
};

/// `RDI_NameMapNode`: `match_idx_or_idx_run_first` is the match where
/// there is one, the first of an index run where there are more.
pub const NameMapNode = extern struct {
    string_idx: u32 = 0,
    match_count: u32 = 0,
    match_idx_or_idx_run_first: u32 = 0,
};

/// Each section kind's element type (`RDI_SectionElementType_*`), by kind.
pub fn ElementType(comptime k: SectionKind) type {
    return switch (k) {
        .null, .string_data, .locations_bytecode_data, .locations_constant_data => u8,
        .top_level_info => TopLevelInfo,
        .string_table, .index_runs, .source_line_map_numbers, .source_line_map_ranges => u32,
        .binary_sections => BinarySection,
        .file_path_nodes => FilePathNode,
        .source_files => SourceFile,
        .line_tables => LineTable,
        .line_info_voffs, .source_line_map_voffs, .scope_voff_data, .timestamps => u64,
        .line_info_lines => Line,
        .line_info_columns => Column,
        .source_line_maps => SourceLineMap,
        .units => Unit,
        .unit_vmap, .scope_vmap, .global_vmap => VMapEntry,
        .namespaces => Namespace,
        .type_nodes => types.TypeNode,
        .udts => types.Udt,
        .members => types.Member,
        .enum_members => types.EnumMember,
        .scopes => Scope,
        .inline_sites => InlineSite,
        .global_variables, .thread_variables, .constants, .procedures, .local_variables => Symbol,
        .locations_set_elements => LocationSetElement,
        .md5_checksums => Md5,
        .sha1_checksums => Sha1,
        .sha256_checksums => Sha256,
        .name_maps => NameMap,
        .name_map_buckets => NameMapBucket,
        .name_map_nodes => NameMapNode,
        _ => u8,
    };
}

/// `rdi_section_element_size_table`, with the size of `RDI_U8` for the
/// `COUNT` entry and for any kind past it.
pub fn elementSize(k: SectionKind) u16 {
    const i = @backingInt(k);
    return if (i < SectionKind.count) element_sizes[i] else 1;
}

const element_sizes = blk: {
    var sizes: [SectionKind.count]u16 = undefined;
    for (&sizes, 0..) |*s, i| s.* = @sizeOf(ElementType(@fromBackingInt(i)));
    break :blk sizes;
};

/// `rdi_hash`: djb2, which name maps are built on.
pub fn hash(data: []const u8) u64 {
    if (data.len == 0) return 0;
    var result: u64 = 5381;
    for (data) |c| result = (result << 5) +% result +% c;
    return result;
}

comptime {
    // the sizes of the reference's C structures, which the file lays out
    const expect = .{
        .{ Header, 24 },        .{ Section, 32 },      .{ VMapEntry, 16 },        .{ TopLevelInfo, 48 },
        .{ BinarySection, 40 }, .{ FilePathNode, 20 }, .{ SourceFile, 20 },       .{ Unit, 64 },
        .{ LineTable, 20 },     .{ Line, 8 },          .{ Column, 4 },            .{ SourceLineMap, 20 },
        .{ Namespace, 12 },     .{ Symbol, 32 },       .{ Scope, 36 },            .{ InlineSite, 16 },
        .{ NameMap, 16 },       .{ NameMapBucket, 8 }, .{ NameMapNode, 12 },      .{ LocationSetElement, 24 },
        .{ Md5, 16 },           .{ Sha1, 20 },         .{ Sha256, 32 },           .{ types.TypeNode, 20 },
        .{ types.Udt, 32 },     .{ types.Member, 16 }, .{ types.EnumMember, 16 },
    };
    for (expect) |e| {
        if (@sizeOf(e[0]) != e[1]) @compileError("RDI record size mismatch: " ++ @typeName(e[0]));
    }
}

test "rdi: hash is djb2" {
    try std.testing.expectEqual(@as(u64, 0), hash(""));
    try std.testing.expectEqual(@as(u64, 5381 * 33 + 'a'), hash("a"));
}
