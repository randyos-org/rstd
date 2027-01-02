//! What a PE image's headers say: its machine, base, entry point, sections
//! and data directories. Ported from the RAD Debugger's `pe/pe.c`
//! (`PE_BinInfo`, `pe_bin_info_from_data`, `pe_data_directory_from_idx`,
//! `pe_foff_from_voff`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const format = rstd.pe.format;
const coff = rstd.pe.coff;

const Allocator = std.mem.Allocator;
const Range = bytes.Range;
const BinInfo = @This();

pub const Machine = std.coff.IMAGE.FILE.MACHINE;

machine: Machine,
image_base: u64,
/// A virtual offset.
entry_point: u64,
timestamp: u32,
image_size: u32,
is_pe32: bool,
subsystem: std.coff.Subsystem,
characteristics: std.coff.Header.Flags,
check_sum: u32,
virt_section_align: u64,
file_section_align: u64,
/// The section table, read out of the file.
sections: []coff.SectionHeader,
symbol_count: u64,
optional_header_off: u64,
section_table_range: Range,
symbol_table_range: Range,
string_table_range: Range,
data_dir_range: Range,
/// Each data directory's file and virtual range, `format.data_directory_count`
/// at least, empty where the image has none.
data_dir_franges: []Range,
data_dir_vranges: []Range,
/// How many data directories the image has.
data_dir_count: u32,
tls_header: format.TlsHeader64,

pub const Error = error{
    /// The DOS or PE magic number is wrong.
    NotPe,
    /// A header or the section table runs past the end of the file.
    TruncatedHeader,
    /// The optional header's magic number is neither PE32's nor PE32+'s.
    UnknownOptionalHeader,
} || Allocator.Error;

/// Whether `data` starts as a PE image does. `pe_check_magic`.
pub fn checkMagic(data: []const u8) bool {
    if (bytes.readAt(u16, data, 0) != format.dos_magic) return false;
    const off = bytes.readAt(u32, data, format.dos_coff_offset_at) orelse return false;
    return bytes.readAt(u32, data, off) == format.pe_magic;
}

/// Reads the headers of the image `data`. `pe_bin_info_from_data`; where
/// the reference clamps a truncated header, this is an error.
pub fn init(gpa: Allocator, data: []const u8) Error!BinInfo {
    if (data.len < format.dos_header_size) return error.TruncatedHeader;
    if (bytes.readAt(u16, data, 0) != format.dos_magic) return error.NotPe;
    const coff_off = bytes.readAt(u32, data, format.dos_coff_offset_at) orelse return error.TruncatedHeader;
    const magic = bytes.readAt(u32, data, coff_off) orelse return error.TruncatedHeader;
    if (magic != format.pe_magic) return error.NotPe;

    const file_header_off = @as(u64, coff_off) + 4;
    const fh = bytes.readAt(std.coff.Header, data, file_header_off) orelse return error.TruncatedHeader;
    const optional_size: u64 = fh.size_of_optional_header;
    const optional_min = file_header_off + @sizeOf(std.coff.Header);
    const optional_max = optional_min + optional_size;
    if (optional_max > data.len) return error.TruncatedHeader;

    const sec_off = optional_max;
    const sec_size = @as(u64, fh.number_of_sections) * @sizeOf(coff.SectionHeader);
    if (sec_off + sec_size > data.len) return error.TruncatedHeader;
    const sections = try gpa.alloc(coff.SectionHeader, fh.number_of_sections);
    errdefer gpa.free(sections);
    for (sections, 0..) |*s, i| s.* = bytes.readAt(coff.SectionHeader, data, sec_off + i * @sizeOf(coff.SectionHeader)).?;

    const symbol_off: u64 = fh.pointer_to_symbol_table;
    const symbol_count: u64 = fh.number_of_symbols;
    // a COFF_Symbol16 is 18 bytes
    const string_table_off = symbol_off + 18 * symbol_count;

    var info: BinInfo = .{
        .machine = fh.machine,
        .image_base = 0,
        .entry_point = 0,
        .timestamp = fh.time_date_stamp,
        .image_size = 0,
        .is_pe32 = false,
        .subsystem = .UNKNOWN,
        .characteristics = fh.flags,
        .check_sum = 0,
        .virt_section_align = 0,
        .file_section_align = 0,
        .sections = sections,
        .symbol_count = symbol_count,
        .optional_header_off = optional_min,
        .section_table_range = .{ .min = sec_off, .max = sec_off + sec_size },
        .symbol_table_range = .{ .min = symbol_off, .max = symbol_off + 18 * symbol_count },
        .string_table_range = .{ .min = string_table_off, .max = data.len },
        .data_dir_range = .{},
        .data_dir_franges = &.{},
        .data_dir_vranges = &.{},
        .data_dir_count = 0,
        .tls_header = .{},
    };

    var reported_dir_off: u64 = 0;
    var reported_dir_count: u32 = 0;
    if (optional_size > 0) {
        const opt_magic = bytes.readAt(u16, data, optional_min) orelse return error.TruncatedHeader;
        switch (opt_magic) {
            format.pe32_magic => {
                const h = bytes.readAt(std.coff.OptionalHeader.PE32, data, optional_min) orelse return error.TruncatedHeader;
                setFromOptional(&info, h);
                info.is_pe32 = true;
                reported_dir_off = @sizeOf(std.coff.OptionalHeader.PE32);
                reported_dir_count = h.number_of_rva_and_sizes;
            },
            format.pe32plus_magic => {
                const h = bytes.readAt(std.coff.OptionalHeader.@"PE32+", data, optional_min) orelse return error.TruncatedHeader;
                setFromOptional(&info, h);
                reported_dir_off = @sizeOf(std.coff.OptionalHeader.@"PE32+");
                reported_dir_count = h.number_of_rva_and_sizes;
            },
            else => return error.UnknownOptionalHeader,
        }
        const dir_max: u64 = if (optional_size > reported_dir_off) (optional_size - reported_dir_off) / @sizeOf(std.coff.ImageDataDirectory) else 0;
        const count: u32 = @intCast(@min(reported_dir_count, dir_max));
        info.data_dir_count = count;
        const slots = @max(count, format.data_directory_count);
        info.data_dir_franges = try gpa.alloc(Range, slots);
        errdefer gpa.free(info.data_dir_franges);
        info.data_dir_vranges = try gpa.alloc(Range, slots);
        @memset(info.data_dir_franges, .{});
        @memset(info.data_dir_vranges, .{});
        const dirs_off = optional_min + reported_dir_off;
        for (0..count) |i| {
            const dir = bytes.readAt(std.coff.ImageDataDirectory, data, dirs_off + i * @sizeOf(std.coff.ImageDataDirectory)) orelse continue;
            const foff = coff.foffFromVoff(sections, dir.virtual_address);
            info.data_dir_franges[i] = .{ .min = foff, .max = foff + dir.size };
            info.data_dir_vranges[i] = .{ .min = dir.virtual_address, .max = @as(u64, dir.virtual_address) + dir.size };
        }
        info.data_dir_range = .{ .min = dirs_off, .max = dirs_off + count * @sizeOf(std.coff.ImageDataDirectory) };
    } else {
        info.data_dir_franges = try gpa.alloc(Range, format.data_directory_count);
        errdefer gpa.free(info.data_dir_franges);
        info.data_dir_vranges = try gpa.alloc(Range, format.data_directory_count);
        @memset(info.data_dir_franges, .{});
        @memset(info.data_dir_vranges, .{});
    }

    // the TLS header, the 32-bit one widened
    const tls_index = @backingInt(format.DataDirectoryIndex.tls);
    if (tls_index < info.data_dir_count) {
        const r = info.data_dir_franges[tls_index];
        if (r.min != 0 and r.min < r.max and r.max <= data.len) {
            if (info.is_pe32) {
                if (bytes.readAt(format.TlsHeader32, data, r.min)) |h| info.tls_header = .{
                    .raw_data_start = h.raw_data_start,
                    .raw_data_end = h.raw_data_end,
                    .index_address = h.index_address,
                    .callbacks_address = h.callbacks_address,
                    .zero_fill_size = h.zero_fill_size,
                    .characteristics = h.characteristics,
                };
            } else if (bytes.readAt(format.TlsHeader64, data, r.min)) |h| info.tls_header = h;
        }
    }
    return info;
}

fn setFromOptional(info: *BinInfo, h: anytype) void {
    info.image_base = h.image_base;
    info.image_size = h.size_of_image;
    info.entry_point = h.standard.address_of_entry_point;
    info.subsystem = h.subsystem;
    info.check_sum = h.checksum;
    info.virt_section_align = h.section_alignment;
    info.file_section_align = h.file_alignment;
}

pub fn deinit(info: *BinInfo, gpa: Allocator) void {
    gpa.free(info.sections);
    gpa.free(info.data_dir_franges);
    gpa.free(info.data_dir_vranges);
    info.* = undefined;
}

/// The bytes of a data directory, empty where the image has none.
pub fn directory(info: *const BinInfo, data: []const u8, index: format.DataDirectoryIndex) error{DirectoryPastEnd}![]const u8 {
    const i = @backingInt(index);
    if (i >= info.data_dir_count) return "";
    const r = info.data_dir_franges[i];
    if (r.len() == 0) return "";
    if (r.max > data.len) return error.DirectoryPastEnd;
    return data[@intCast(r.min)..@intCast(r.max)];
}

/// The file offset of virtual offset `voff`, 0 where no section with data
/// holds it. `pe_foff_from_voff`.
pub fn foffFromVoff(info: *const BinInfo, voff: u64) u64 {
    return coff.foffFromVoff(info.sections, voff);
}

/// A section's name, long names read from the COFF string table.
pub fn sectionName(info: *const BinInfo, data: []const u8, index: usize) []const u8 {
    return coff.sectionName(info.string_table_range.of(data), &info.sections[index]);
}

/// The size of an address on the image's machine, 0 where it is unknown
/// (`bit_size_from_arch`).
pub fn addressSize(info: *const BinInfo) u64 {
    return switch (info.machine) {
        .AMD64, .ARM64 => 8,
        .I386, .ARMNT => 4,
        else => 0,
    };
}
