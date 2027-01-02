//! The export table. Ported from the RAD Debugger's `pe/pe.c`
//! (`pe_exports_from_data`, `PE_ParsedExport`, `PE_ParsedExportTable`) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const coff = rstd.pe.coff;

const Allocator = std.mem.Allocator;
const Range = bytes.Range;

pub const Export = struct {
    /// `DLL.name` where the export forwards to another DLL, else empty.
    forwarder: []const u8 = "",
    /// Empty for an export by ordinal only.
    name: []const u8 = "",
    voff: u64 = 0,
    ordinal: u64 = 0,
};

pub const ExportTable = struct {
    flags: u32 = 0,
    time_stamp: u32 = 0,
    major_ver: u16 = 0,
    minor_ver: u16 = 0,
    ordinal_base: u64 = 0,
    /// The named ones first, in the name table's order, then those by
    /// ordinal only.
    exports: []Export = &.{},

    pub fn deinit(t: *ExportTable, gpa: Allocator) void {
        gpa.free(t.exports);
        t.* = undefined;
    }
};

pub const Error = error{
    /// A name's ordinal is past the export address table.
    BadOrdinal,
} || Allocator.Error;

/// The exports of the directory at `dir_file_range` and `dir_virt_range` of
/// `raw_data`; empty where its tables are missing. `pe_exports_from_data`;
/// where the reference asserts on a bad ordinal, this is an error.
pub fn exportsFromData(gpa: Allocator, sections: []const coff.SectionHeader, raw_data: []const u8, dir_file_range: Range, dir_virt_range: Range) Error!ExportTable {
    const header = bytes.readAt(std.coff.ExportDirectoryTable, dir_file_range.of(raw_data), 0) orelse return .{};
    const name_off = coff.foffFromVoff(sections, header.name_pointer_table_rva);
    const addr_off = coff.foffFromVoff(sections, header.export_address_table_rva);
    const ord_off = coff.foffFromVoff(sections, header.ordinal_table_rva);
    const n_names: u64 = header.number_of_names;
    const n_addrs: u64 = header.number_of_entries;
    if (name_off + 4 * n_names > raw_data.len or addr_off + 4 * n_addrs > raw_data.len or ord_off + 2 * n_names > raw_data.len) return .{};

    // both fit in memory, as their tables are in `raw_data`
    const names: usize = @intCast(n_names);
    const addrs: usize = @intCast(n_addrs);
    // the address table's nonzero entries; a NONAME export has no name
    var count: usize = 0;
    for (0..addrs) |i| {
        if (bytes.readAt(u32, raw_data, addr_off + 4 * i).? != 0) count += 1;
    }
    const used = try gpa.alloc(bool, addrs);
    defer gpa.free(used);
    @memset(used, false);
    var list: std.ArrayList(Export) = try .initCapacity(gpa, count);
    errdefer list.deinit(gpa);

    for (0..names) |i| {
        const name_voff = bytes.readAt(u32, raw_data, name_off + 4 * i).?;
        const name = bytes.cstrAt(raw_data, coff.foffFromVoff(sections, name_voff));
        const ordinal_nb = bytes.readAt(u16, raw_data, ord_off + 2 * i).?;
        if (ordinal_nb >= n_addrs) return error.BadOrdinal;
        used[ordinal_nb] = true;
        const voff = bytes.readAt(u32, raw_data, addr_off + 4 * @as(u64, ordinal_nb)).?;
        var forwarder: []const u8 = "";
        if (dir_virt_range.contains(voff)) forwarder = bytes.cstrAt(raw_data, coff.foffFromVoff(sections, voff));
        try list.append(gpa, .{ .forwarder = forwarder, .name = name, .voff = voff, .ordinal = @as(u64, header.ordinal_base) + ordinal_nb });
    }
    for (0..addrs) |nb| {
        const voff = bytes.readAt(u32, raw_data, addr_off + 4 * nb).?;
        if (voff != 0 and !used[nb]) try list.append(gpa, .{ .voff = voff, .ordinal = @as(u64, header.ordinal_base) + nb });
    }
    return .{
        .flags = header.flags,
        .time_stamp = header.time_date_stamp,
        .major_ver = header.major_version,
        .minor_ver = header.minor_version,
        .ordinal_base = header.ordinal_base,
        .exports = try list.toOwnedSlice(gpa),
    };
}
