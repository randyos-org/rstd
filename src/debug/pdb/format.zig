//! The PDB structures the readers use that `std.pdb` does not declare.
//! Ported from the RAD Debugger's `pdb/pdb.h` at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");
const rstd = @import("rstd");
const msf = rstd.debug.pdb.msf;

/// `PDB_FixedStream`.
pub const FixedStream = struct {
    pub const info: msf.StreamNumber = 1;
    pub const tpi: msf.StreamNumber = 2;
    pub const dbi: msf.StreamNumber = 3;
    pub const ipi: msf.StreamNumber = 4;
};

/// `PDB_InfoVersion`.
pub const InfoVersion = struct {
    pub const vc2: u32 = 19941610;
    pub const vc4: u32 = 19950623;
    pub const vc41: u32 = 19950814;
    pub const vc50: u32 = 19960307;
    pub const vc98: u32 = 19970604;
    pub const vc70_dep: u32 = 19990604;
    pub const vc70: u32 = 20000404;
    pub const vc80: u32 = 20030901;
    pub const vc110: u32 = 20091201;
    pub const vc140: u32 = 20140508;
};

/// `PDB_FeatureSig`.
pub const FeatureSig = struct {
    pub const null_sig: u32 = 0;
    pub const vc110: u32 = InfoVersion.vc110;
    pub const vc140: u32 = InfoVersion.vc140;
    pub const no_type_merge: u32 = 0x4D544F4E;
    pub const minimal_debug_info: u32 = 0x494E494D;
};

/// `PDB_FeatureFlags`.
pub const FeatureFlags = packed struct(u32) {
    has_id_stream: bool = false,
    no_type_merge: bool = false,
    minimal_dbg_info: bool = false,
    _: u29 = 0,
};

pub const string_table_magic: u32 = 0xEFFEEFFE;
pub const invalid_string_index: u32 = 0xffff_ffff;

pub const names_stream_name = "/names";
pub const link_info_stream_name = "/LinkInfo";
pub const src_header_block_stream_name = "/src/headerblock";

/// The streams DBI's optional debug header names (`PDB_DbiStream`).
pub const DbiStream = enum(u32) {
    fpo,
    exception,
    fixup,
    omap_to_src,
    omap_from_src,
    section_header,
    token_rdi_map,
    xdata,
    pdata,
    new_fpo,
    section_header_orig,
};

pub const dbi_stream_count = 11;
pub const dbi_header_signature_v1: u32 = 0xffff_ffff;

/// `PDB_DbiSCVersion_*`, the section contributions' versions.
pub const dbi_sc_version_1: u32 = 0xeffe0000 +% 19970605;
pub const dbi_sc_version_2: u32 = 0xeffe0000 +% 20140516;

/// `PDB_DbiSC40`, a section contribution without its checksums.
pub const DbiSc40 = extern struct {
    sec: u16,
    pad0: u16,
    sec_off: u32,
    size: u32,
    flags: u32,
    mod: u16,
    pad1: u16,
};

pub const tpi_version_impv80: u32 = 20040203;

/// `PDB_GsiSignature_Basic`, `PDB_GsiVersion_V70`.
pub const gsi_signature_basic: u32 = 0xffff_ffff;
pub const gsi_version_v70: u32 = 0xeffe0000 +% 19990810;

/// `PDB_GsiHeader`.
pub const GsiHeader = extern struct {
    signature: u32,
    version: u32,
    hash_record_arr_size: u32,
    bucket_data_size: u32,
};

/// `PDB_GsiHashRecord`.
pub const GsiHashRecord = extern struct {
    symbol_off: u32,
    cref: u32,
};

/// `PDB_PsiHeader`, which precedes the public symbols' GSI.
pub const PsiHeader = extern struct {
    sym_hash_size: u32,
    addr_map_size: u32,
    thunk_count: u32,
    thunk_size: u32,
    isec_thunk_table: u16,
    padding: u16,
    sec_thunk_table_off: u32,
    sec_count: u32,
};
