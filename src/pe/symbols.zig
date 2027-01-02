//! The COFF symbol table that GCC's and LLVM's linkers leave in an image
//! made for MinGW (Microsoft's PE format, "COFF Symbol Table").

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const BinInfo = rstd.pe.BinInfo;

/// A record's size; the ones that say more of a symbol have the same.
const record_size = 18;

pub const Symbol = struct {
    name: []const u8,
    /// In its section, for a symbol of one.
    value: u32,
    /// The section's number from 1 on; below that for none.
    section: i16,
    type: u16,
    storage_class: std.coff.StorageClass,

    pub fn isFunction(s: *const Symbol) bool {
        return s.type >> 4 == 2;
    }

    /// The symbol's virtual offset, null where it is in no section.
    pub fn voff(s: *const Symbol, info: *const BinInfo) ?u64 {
        if (s.section < 1 or s.section > info.sections.len) return null;
        return @as(u64, info.sections[@intCast(s.section - 1)].virtual_address) + s.value;
    }
};

/// Iterates the symbols of the image `data`, whose headers `info` are, up
/// to one cut short.
pub const Iterator = struct {
    records: []const u8,
    strings: []const u8,

    pub fn init(info: *const BinInfo, data: []const u8) Iterator {
        if (info.symbol_table_range.min == 0) return .{ .records = "", .strings = "" };
        return .{ .records = info.symbol_table_range.of(data), .strings = info.string_table_range.of(data) };
    }

    pub fn next(it: *Iterator) ?Symbol {
        if (it.records.len < record_size) return null;
        const r = it.records[0..record_size];
        const more = @as(usize, r[17]) * record_size;
        it.records = it.records[@min(record_size + more, it.records.len)..];
        // a name longer than 8 bytes is in the string table
        const long = std.mem.readInt(u32, r[0..4], .little) == 0;
        return .{
            .name = if (long) bytes.cstrAt(it.strings, std.mem.readInt(u32, r[4..8], .little)) else std.mem.sliceTo(r[0..8], 0),
            .value = std.mem.readInt(u32, r[8..12], .little),
            .section = std.mem.readInt(i16, r[12..14], .little),
            .type = std.mem.readInt(u16, r[14..16], .little),
            .storage_class = @fromBackingInt(r[16]),
        };
    }
};
