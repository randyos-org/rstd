//! The maker's input: what a converter builds before baking (units, source
//! files, line tables, types, symbols, scopes and their locations), as the
//! `RDIM_*` types of the RAD Debugger's `lib_rdi_make/rdi_make.h` at
//! d33d0a49 (MIT; Epic Games Tools). Elements live in chunk lists, so a
//! pointer to one stays good, and refer to each other by pointer; baking
//! turns those pointers into indices.

const std = @import("std");
const format = @import("../format.zig");
const types = @import("../types.zig");
const location = @import("../location.zig");
const eval = @import("../eval.zig");
const chunk_list = @import("chunk_list.zig");
const x86_frames = @import("../../unwind/x86_frames.zig");

const ChunkList = chunk_list.ChunkList;

/// `RDIM_Subset`: the parts of a file a bake makes.
pub const Subset = enum(u5) {
    binary_sections,
    units,
    procedures,
    global_variables,
    thread_variables,
    constants,
    scopes,
    locals,
    types,
    udts,
    line_info,
    inline_line_info,
    global_variable_name_map,
    thread_variable_name_map,
    procedure_name_map,
    constant_name_map,
    type_name_map,
    link_name_procedure_name_map,
    normal_source_path_name_map,
    namespaces,
    source_line_maps,

    /// `RDIM_SubsetFlag_*`.
    pub fn flag(s: Subset) SubsetFlags {
        return @as(SubsetFlags, 1) << @backingInt(s);
    }
};

/// `RDIM_SubsetFlags`: a set of `Subset` flags.
pub const SubsetFlags = u32;

/// `RDIM_SubsetFlag_NameMaps`: every name map subset.
pub const subset_flag_name_maps: SubsetFlags = blk: {
    var flags: SubsetFlags = 0;
    for ([_]Subset{
        .global_variable_name_map,     .thread_variable_name_map,    .procedure_name_map, .constant_name_map, .type_name_map,
        .link_name_procedure_name_map, .normal_source_path_name_map,
    }) |s| flags |= s.flag();
    break :blk flags;
};

/// `RDIM_SubsetFlag_All`.
pub const subset_flag_all: SubsetFlags = 0xffffffff;

/// `RDIM_Rng1U64`.
pub const Rng1U64 = struct {
    min: u64 = 0,
    max: u64 = 0,
};

/// `RDIM_Rng1U64Node`.
pub const Rng1U64Node = struct {
    next: ?*Rng1U64Node = null,
    v: Rng1U64 = .{},
};

/// `RDIM_Rng1U64List`.
pub const Rng1U64List = struct {
    first: ?*Rng1U64Node = null,
    last: ?*Rng1U64Node = null,
    count: u64 = 0,
    min: u64 = 0,
};

/// `RDIM_Rng1U64ChunkList`: ranges in chunks, and the least `min`.
pub const Rng1U64ChunkList = struct {
    chunks: ChunkList(Rng1U64, struct {}) = .{},
    min: u64 = 0,
};

/// `RDIM_TopLevelInfo`.
pub const TopLevelInfo = struct {
    arch: format.Arch = .null,
    exe_name: []const u8 = "",
    exe_hash: u64 = 0,
    voff_max: u64 = 0,
    guid: format.Guid = .{},
    producer_name: []const u8 = "",
};

/// `RDIM_BinarySection`.
pub const BinarySection = struct {
    name: []const u8 = "",
    flags: u32 = 0,
    voff_first: u64 = 0,
    voff_opl: u64 = 0,
    foff_first: u64 = 0,
    foff_opl: u64 = 0,
};

/// `RDIM_BinarySectionNode`.
pub const BinarySectionNode = struct {
    next: ?*BinarySectionNode = null,
    v: BinarySection = .{},
};

/// `RDIM_BinarySectionList`.
pub const BinarySectionList = struct {
    first: ?*BinarySectionNode = null,
    last: ?*BinarySectionNode = null,
    count: u64 = 0,
};

/// `RDIM_SrcFileLineMapFragment`: a line sequence of a source file.
pub const SrcFileLineMapFragment = struct {
    next: ?*SrcFileLineMapFragment = null,
    seq: *LineSequence,
};

/// `RDIM_SrcFile`.
pub const SrcFile = struct {
    chunk: ?*SrcFileChunkList.Node = null,
    path: []const u8 = "",
    first_line_map_fragment: ?*SrcFileLineMapFragment = null,
    last_line_map_fragment: ?*SrcFileLineMapFragment = null,
    total_line_count: u64 = 0,
    checksum_kind: format.ChecksumKind = .null,
    checksum: []const u8 = "",
};

/// `RDIM_SrcFileChunkList`.
pub const SrcFileChunkList = ChunkList(SrcFile, struct {
    source_line_map_count: u64 = 0,
    total_line_count: u64 = 0,
});

/// `RDIM_LineSequence`: `voffs` has `line_count + 1` entries, `line_nums`
/// `line_count`, and `col_nums`, if any, `2 * line_count`.
pub const LineSequence = struct {
    src_file: ?*SrcFile = null,
    voffs: []const u64 = &.{},
    line_nums: []const u32 = &.{},
    col_nums: ?[]const u16 = null,
    line_count: u64 = 0,
};

/// `RDIM_LineSequenceNode`.
pub const LineSequenceNode = struct {
    next: ?*LineSequenceNode = null,
    v: LineSequence = .{},
};

/// `RDIM_LineTable`.
pub const LineTable = struct {
    chunk: ?*LineTableChunkList.Node = null,
    first_seq: ?*LineSequenceNode = null,
    last_seq: ?*LineSequenceNode = null,
    seq_count: u64 = 0,
    line_count: u64 = 0,
    col_count: u64 = 0,
};

/// `RDIM_LineTableChunkList`.
pub const LineTableChunkList = ChunkList(LineTable, struct {
    total_seq_count: u64 = 0,
    total_line_count: u64 = 0,
    total_col_count: u64 = 0,
});

/// `RDIM_Namespace`.
pub const Namespace = struct {
    chunk: ?*NamespaceChunkList.Node = null,
    parent_namespace: ?*Namespace = null,
    parent_scope: ?*Scope = null,
    parent_type: ?*Type = null,
    name: []const u8 = "",
};

/// `RDIM_NamespaceChunkList`.
pub const NamespaceChunkList = ChunkList(Namespace, struct {});

/// `RDIM_DataModel`.
pub const DataModel = enum {
    null,
    ilp32,
    llp64,
    lp64,
    ilp64,
    silp64,
};

/// `RDIM_Type`. Functions and methods have `count` parameter types; a
/// null one is the nil type.
pub const Type = struct {
    chunk: ?*TypeChunkList.Node = null,
    kind: types.TypeKind = .null,
    byte_size: u32 = 0,
    flags: u32 = 0,
    off: u32 = 0,
    count: u32 = 0,
    name: []const u8 = "",
    direct_type: ?*Type = null,
    param_types: []const ?*Type = &.{},
    /// What a pointer to a member is of; the reference has no such field.
    owner_type: ?*Type = null,
    udt: ?*Udt = null,
};

/// `RDIM_TypeChunkList`.
pub const TypeChunkList = ChunkList(Type, struct {});

/// `RDIM_UDTMember`.
pub const UdtMember = struct {
    next: ?*UdtMember = null,
    kind: types.MemberKind = .null,
    name: []const u8 = "",
    type: ?*Type = null,
    off: u32 = 0,
};

/// `RDIM_UDTEnumVal`.
pub const UdtEnumVal = struct {
    next: ?*UdtEnumVal = null,
    name: []const u8 = "",
    val: u64 = 0,
};

/// `RDIM_UDT`.
pub const Udt = struct {
    chunk: ?*UdtChunkList.Node = null,
    self_type: ?*Type = null,
    first_member: ?*UdtMember = null,
    last_member: ?*UdtMember = null,
    first_enum_val: ?*UdtEnumVal = null,
    last_enum_val: ?*UdtEnumVal = null,
    member_count: u32 = 0,
    enum_val_count: u32 = 0,
    src_file: ?*SrcFile = null,
    line: u32 = 0,
    col: u32 = 0,
    container_scope: ?*Scope = null,
    container_namespace: ?*Namespace = null,
    container_type: ?*Type = null,
};

/// `RDIM_UDTChunkList`.
pub const UdtChunkList = ChunkList(Udt, struct {
    total_member_count: u64 = 0,
    total_enum_val_count: u64 = 0,
});

/// `RDIM_EvalBytecodeOp`: the op and the low `p_size` bytes of `p`.
pub const EvalBytecodeOp = struct {
    next: ?*EvalBytecodeOp = null,
    op: eval.EvalOp = .stop,
    p_size: u32 = 0,
    p: u64 = 0,
};

/// `RDIM_EvalBytecode`.
pub const EvalBytecode = struct {
    first_op: ?*EvalBytecodeOp = null,
    last_op: ?*EvalBytecodeOp = null,
    op_count: u32 = 0,
    encoded_size: u32 = 0,
};

/// `RDIM_Location`.
pub const Location = struct {
    kind: location.LocationKind = .null,
    reg_code: u8 = 0,
    offset: u64 = 0,
    bytecode: EvalBytecode = .{},
    value_data: []const u8 = "",
};

/// `RDIM_LocationCase`: where a symbol is over a range of addresses.
pub const LocationCase = struct {
    next: ?*LocationCase = null,
    location: Location = .{},
    voff_range: Rng1U64 = .{},
};

/// `RDIM_LocationCaseList`.
pub const LocationCaseList = struct {
    first: ?*LocationCase = null,
    last: ?*LocationCase = null,
    count: u64 = 0,
};

/// `RDIM_Symbol`: a procedure, variable or constant.
pub const Symbol = struct {
    chunk: ?*SymbolChunkList.Node = null,
    is_thunk: bool = false,
    is_extern: bool = false,
    is_param: bool = false,
    name: []const u8 = "",
    link_name: []const u8 = "",
    type: ?*Type = null,
    container_scope: ?*Scope = null,
    container_type: ?*Type = null,
    container_namespace: ?*Namespace = null,
    root_scope: ?*Scope = null,
    location_cases: LocationCaseList = .{},
};

/// `RDIM_SymbolChunkList`.
pub const SymbolChunkList = ChunkList(Symbol, struct {});

/// `RDIM_InlineSite`.
pub const InlineSite = struct {
    chunk: ?*InlineSiteChunkList.Node = null,
    name: []const u8 = "",
    type: ?*Type = null,
    owner: ?*Type = null,
    line_table: ?*LineTable = null,
};

/// `RDIM_InlineSiteChunkList`.
pub const InlineSiteChunkList = ChunkList(InlineSite, struct {});

/// `RDIM_Scope`.
pub const Scope = struct {
    chunk: ?*ScopeChunkList.Node = null,
    symbol: ?*Symbol = null,
    parent_scope: ?*Scope = null,
    first_child: ?*Scope = null,
    last_child: ?*Scope = null,
    next_sibling: ?*Scope = null,
    voff_ranges: Rng1U64List = .{},
    inline_site: ?*InlineSite = null,
    locals: SymbolChunkList = .{},
};

/// `RDIM_ScopeChunkList`.
pub const ScopeChunkList = ChunkList(Scope, struct {
    scope_voff_count: u64 = 0,
    local_count: u64 = 0,
});

/// `RDIM_Unit`: a compilation unit and what it holds.
pub const Unit = struct {
    chunk: ?*UnitChunkList.Node = null,
    unit_name: []const u8 = "",
    compiler_name: []const u8 = "",
    source_file: []const u8 = "",
    object_file: []const u8 = "",
    archive_file: []const u8 = "",
    build_path: []const u8 = "",
    language: format.Language = .null,
    line_table: ?*LineTable = null,
    voff_ranges: Rng1U64ChunkList = .{},
    global_variables: SymbolChunkList = .{},
    thread_variables: SymbolChunkList = .{},
    constants: SymbolChunkList = .{},
    procedures: SymbolChunkList = .{},
    scopes: ScopeChunkList = .{},
    inline_sites: InlineSiteChunkList = .{},
};

/// `RDIM_UnitChunkList`.
pub const UnitChunkList = ChunkList(Unit, struct {});

/// `RDIM_BakeParams`: everything a bake takes.
pub const BakeParams = struct {
    subset_flags: SubsetFlags = 0,
    skip_scope_vmap: bool = false,
    top_level_info: TopLevelInfo = .{},
    binary_sections: BinarySectionList = .{},
    units: UnitChunkList = .{},
    namespaces: NamespaceChunkList = .{},
    types: TypeChunkList = .{},
    udts: UdtChunkList = .{},
    src_files: SrcFileChunkList = .{},
    line_tables: LineTableChunkList = .{},
    /// rstd's own (`../call_sites.zig`); one for each `return_voff`. The
    /// bake sorts them.
    call_sites: []CallSite = &.{},
    /// rstd's own (`../frames.zig`); of a 32-bit program.
    frames: x86_frames.Table = .{},
};

/// What a call gives the function it calls.
pub const CallSite = struct {
    /// The image offset of the instruction the call returns to.
    return_voff: u32,
    values: []const CallSiteValue,
};

/// The register `reg_code` as the function begins, computed in its caller.
pub const CallSiteValue = struct {
    reg_code: u8,
    location: Location,
};
