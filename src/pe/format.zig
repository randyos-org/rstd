//! The PE structures the readers use that `std.coff` does not declare.
//! Ported from the RAD Debugger's `pe/pe.h` at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");

pub const dos_magic: u16 = 0x5a4d;
pub const pe_magic: u32 = 0x00004550;
pub const pe32_magic: u16 = 0x010b;
pub const pe32plus_magic: u16 = 0x020b;

/// The start of the DOS header: its magic number and, at 0x3c, the offset
/// of the PE signature (`PE_DosHeader`).
pub const dos_header_size = 64;
pub const dos_coff_offset_at = 0x3c;

/// `PE_DataDirectoryIndex`.
pub const DataDirectoryIndex = enum(u32) {
    @"export",
    import,
    resources,
    exceptions,
    cert,
    base_reloc,
    debug,
    arch,
    global_ptr,
    tls,
    load_config,
    bound_import,
    import_addr,
    delay_import,
    com_descriptor,
    reserved,
};

pub const data_directory_count = 16;

/// The CodeView record's magic numbers (`PE_CODEVIEW_*_MAGIC`).
pub const codeview_pdb20_magic: u32 = 0x3031424e;
pub const codeview_pdb70_magic: u32 = 0x53445352;
/// "RDI0": a record naming an RDI file instead of a PDB.
pub const codeview_rdi_magic: u32 = 0x30494452;

/// A GUID as PE and PDB store it (`Guid`, `base/base_core.h`).
pub const Guid = extern struct {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [8]u8,

    pub fn eql(a: Guid, b: Guid) bool {
        return a.data1 == b.data1 and a.data2 == b.data2 and a.data3 == b.data3 and std.mem.eql(u8, &a.data4, &b.data4);
    }
};

/// `PE_CvHeaderPDB20`; the path follows it.
pub const CvHeaderPdb20 = extern struct {
    magic: u32,
    offset: u32,
    time_stamp: u32,
    age: u32,
};

/// `PE_CvHeaderPDB70`; the path follows it.
pub const CvHeaderPdb70 = extern struct {
    magic: u32,
    guid: Guid,
    age: u32,
};

/// `PE_CvHeaderRDI`; the path follows it.
pub const CvHeaderRdi = extern struct {
    magic: u32,
    guid: Guid,
};

/// An x64 `.pdata` entry (`PE_IntelPdata`).
pub const IntelPdata = extern struct {
    voff_first: u32,
    voff_one_past_last: u32,
    voff_unwind_info: u32,
};

/// The TLS directory, the 32-bit one widened (`PE_TLSHeader64`).
pub const TlsHeader64 = extern struct {
    raw_data_start: u64 = 0,
    raw_data_end: u64 = 0,
    index_address: u64 = 0,
    callbacks_address: u64 = 0,
    zero_fill_size: u32 = 0,
    characteristics: u32 = 0,
};

/// `PE_TLSHeader32`.
pub const TlsHeader32 = extern struct {
    raw_data_start: u32,
    raw_data_end: u32,
    index_address: u32,
    callbacks_address: u32,
    zero_fill_size: u32,
    characteristics: u32,
};

/// `PE_BaseRelocKind`; some values mean one thing per machine.
pub const BaseRelocKind = struct {
    pub const absolute: u4 = 0;
    pub const high: u4 = 1;
    pub const low: u4 = 2;
    pub const highlow: u4 = 3;
    pub const highadj: u4 = 4;
    pub const dir64: u4 = 10;
};
