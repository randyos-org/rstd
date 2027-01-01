//! DBI, the debug information stream: its ranges, the compilation units
//! with their streams, the section contributions and the section headers.
//! Ported from the RAD Debugger's `pdb/pdb_parse.c` (`pdb_dbi_from_data`,
//! `pdb_comp_unit_array_from_data`,
//! `pdb_comp_unit_contribution_array_from_data`,
//! `pdb_comp_unit_contribution_from_voff__binary_search`,
//! `pdb_coff_section_array_from_data`, `pdb_data_from_dbi_range`,
//! `pdb_data_from_unit_range`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("../debug/pdb/format.zig");
const msf = @import("../debug/pdb/msf.zig");

const Allocator = std.mem.Allocator;
const SectionHeader = std.coff.SectionHeader;

/// DBI's ranges after its header, in order (`PDB_DbiRange`).
pub const Range = enum(u32) {
    module_info,
    sec_con,
    sec_map,
    file_info,
    tsm,
    ec_info,
    dbg_header,
};

const range_count = 7;

/// `PDB_DbiParsed`.
pub const Dbi = struct {
    data: []const u8 = "",
    machine: u16 = 0,
    gsi_sn: msf.StreamNumber = msf.invalid_stream,
    psi_sn: msf.StreamNumber = msf.invalid_stream,
    sym_sn: msf.StreamNumber = msf.invalid_stream,
    range_off: [range_count + 1]u64 = @splat(0),
    /// The streams of `format.DbiStream`, `msf.invalid_stream` for none.
    dbg_streams: [format.dbi_stream_count]msf.StreamNumber = @splat(msf.invalid_stream),

    /// `pdb_dbi_from_data`; empty where the stream is not DBI.
    pub fn init(data: []const u8) Dbi {
        const h = bytes.readAt(std.pdb.DbiStreamHeader, data, 0) orelse return .{};
        if (@as(u32, @bitCast(h.version_signature)) != format.dbi_header_signature_v1) return .{};
        // the order of the ranges in the stream, which is not the header's
        const sizes = [range_count]u64{
            h.mod_info_size,
            h.section_contribution_size,
            h.section_map_size,
            @as(u32, @bitCast(h.source_info_size)),
            @as(u32, @bitCast(h.type_server_size)),
            @as(u32, @bitCast(h.ec_substream_size)),
            @as(u32, @bitCast(h.optional_dbg_header_size)),
        };
        var d: Dbi = .{
            .data = data,
            .machine = h.machine,
            .gsi_sn = h.global_stream_index,
            .psi_sn = h.public_stream_index,
            .sym_sn = h.sym_record_stream,
        };
        var cursor: u64 = @sizeOf(std.pdb.DbiStreamHeader);
        for (sizes, 0..) |size, i| {
            d.range_off[i] = cursor;
            cursor = @min(cursor + size, data.len);
        }
        d.range_off[range_count] = cursor;
        const dbg = d.rangeData(.dbg_header);
        for (&d.dbg_streams, 0..) |*sn, i| sn.* = bytes.readAt(u16, dbg, i * 2) orelse msf.invalid_stream;
        return d;
    }

    /// The bytes of one of DBI's ranges. `pdb_data_from_dbi_range`.
    pub fn rangeData(d: *const Dbi, r: Range) []const u8 {
        const i = @backingInt(r);
        return bytes.clampedSlice(d.data, d.range_off[i], d.range_off[i + 1]);
    }

    /// The stream of one of the optional debug header's entries.
    pub fn dbgStream(d: *const Dbi, s: format.DbiStream) msf.StreamNumber {
        return d.dbg_streams[@backingInt(s)];
    }
};

/// A compilation unit's ranges in its stream (`PDB_DbiCompUnitRange`).
pub const UnitRange = enum(u32) { symbols, c11, c13 };

/// A compilation unit, a module of DBI's module info (`PDB_CompUnit`).
pub const CompUnit = struct {
    sn: msf.StreamNumber,
    /// The offsets of `UnitRange`'s ranges in its stream, the symbols' past
    /// their 4-byte signature.
    range_off: [4]u32,
    obj_name: []const u8,
    group_name: []const u8,

    /// One of its ranges in its stream. `pdb_data_from_unit_range`.
    pub fn rangeData(u: *const CompUnit, streams: *const msf.Parsed, r: UnitRange) []const u8 {
        const data = streams.stream(u.sn);
        const i = @backingInt(r);
        const hi = @min(u.range_off[i + 1], data.len);
        const lo = @min(u.range_off[i], hi);
        return data[lo..hi];
    }
};

/// The compilation units of DBI's module info. `pdb_comp_unit_array_from_data`.
pub fn compUnits(gpa: Allocator, module_info: []const u8) Allocator.Error![]CompUnit {
    var list: std.ArrayList(CompUnit) = .empty;
    errdefer list.deinit(gpa);
    var cursor: u64 = 0;
    while (bytes.readAt(std.pdb.ModInfo, module_info, cursor)) |h| {
        const name_off = cursor + @sizeOf(std.pdb.ModInfo);
        const name = bytes.cstrAt(module_info, name_off);
        const name2_off = name_off + name.len + 1;
        const name2 = bytes.cstrAt(module_info, name2_off);
        var r = [4]u32{ 0, h.sym_byte_size, h.sym_byte_size +% h.c11_byte_size, h.sym_byte_size +% h.c11_byte_size +% h.c13_byte_size };
        // the symbols start with a 4-byte signature
        if (r[1] >= 4) r[0] += 4;
        try list.append(gpa, .{ .sn = h.module_sym_stream, .range_off = r, .obj_name = name, .group_name = name2 });
        cursor = std.mem.alignForward(u64, name2_off + name2.len + 1, 4);
    }
    return list.toOwnedSlice(gpa);
}

/// The virtual range a compilation unit contributes (`PDB_CompUnitContribution`).
pub const Contribution = struct {
    mod: u32,
    voff_first: u64,
    voff_opl: u64,
};

/// The section contributions with a size, as virtual ranges, in the
/// stream's order. `pdb_comp_unit_contribution_array_from_data`.
pub fn contributions(gpa: Allocator, sec_con: []const u8, sections: []const SectionHeader) Allocator.Error![]Contribution {
    const version = bytes.readAt(u32, sec_con, 0) orelse return gpa.alloc(Contribution, 0);
    var item_size: u64 = @sizeOf(format.DbiSc40);
    var off: u64 = 0;
    switch (version) {
        format.dbi_sc_version_1 => {
            item_size = @sizeOf(format.DbiSc40) + 8;
            off = 4;
        },
        format.dbi_sc_version_2 => {
            item_size = @sizeOf(format.DbiSc40) + 12;
            off = 4;
        },
        else => {},
    }
    var list: std.ArrayList(Contribution) = .empty;
    errdefer list.deinit(gpa);
    while (off + item_size <= sec_con.len) : (off += item_size) {
        const sc = bytes.readAt(format.DbiSc40, sec_con, off).?;
        if (sc.size > 0 and 1 <= sc.sec and sc.sec <= sections.len) {
            const voff = @as(u64, sections[sc.sec - 1].virtual_address) + sc.sec_off;
            try list.append(gpa, .{ .mod = sc.mod, .voff_first = voff, .voff_opl = voff + sc.size });
        }
    }
    return list.toOwnedSlice(gpa);
}

/// The contribution holding `voff` among contributions sorted by address.
/// `pdb_comp_unit_contribution_from_voff__binary_search`.
pub fn contributionFromVoff(sorted: []const Contribution, voff: u64) ?*const Contribution {
    var lo: usize = 0;
    var hi: usize = sorted.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const c = &sorted[mid];
        if (voff < c.voff_first) hi = mid else if (c.voff_opl <= voff) lo = mid + 1 else return c;
    }
    return null;
}

/// The section headers of DBI's section header stream, read out.
/// `pdb_coff_section_array_from_data`.
pub fn sectionHeaders(gpa: Allocator, data: []const u8) Allocator.Error![]SectionHeader {
    const out = try gpa.alloc(SectionHeader, data.len / @sizeOf(SectionHeader));
    for (out, 0..) |*s, i| s.* = bytes.readAt(SectionHeader, data, i * @sizeOf(SectionHeader)).?;
    return out;
}
