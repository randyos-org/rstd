//! What the PE readers use of COFF: section names and file offsets.
//! Ported from the RAD Debugger's `coff/coff.c` at d33d0a49 (MIT; Epic
//! Games Tools).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;

pub const SectionHeader = std.coff.SectionHeader;

/// The file offset of virtual offset `voff`, 0 where no section with data
/// holds it. `coff_foff_from_voff`.
pub fn foffFromVoff(sections: []const SectionHeader, voff: u64) u64 {
    for (sections) |s| {
        if (s.virtual_address <= voff and voff < @as(u64, s.virtual_address) + s.virtual_size) {
            if (s.flags.CNT_UNINITIALIZED_DATA) return 0;
            return s.pointer_to_raw_data + (voff - s.virtual_address);
        }
    }
    return 0;
}

/// The section holding virtual offset `voff`, by its index in `sections`.
pub fn sectionFromVoff(sections: []const SectionHeader, voff: u64) ?usize {
    for (sections, 0..) |s, i| {
        if (s.virtual_address <= voff and voff < @as(u64, s.virtual_address) + s.virtual_size) return i;
    }
    return null;
}

/// A section's name, a long one read from `string_table` (`/123` decimal, or
/// `//` with LLVM's base 64). `coff_name_from_section_header`.
pub fn sectionName(string_table: []const u8, header: *const SectionHeader) []const u8 {
    const raw = &header.name;
    const name = raw[0 .. std.mem.findScalar(u8, raw, 0) orelse raw.len];
    if (name.len == 0 or name[0] != '/') return name;
    var off: ?u64 = null;
    if (name.len > 1 and name[1] == '/') {
        if (name.len > 2) {
            var v: u64 = 0;
            off = for (name[2..]) |c| {
                const digit: u64 = switch (c) {
                    'A'...'Z' => c - 'A',
                    'a'...'z' => c - 'a' + 26,
                    '0'...'9' => c - '0' + 52,
                    '+' => 62,
                    '/' => 63,
                    else => break null,
                };
                v = (v << 6) | digit;
            } else v;
        }
    } else {
        off = std.fmt.parseInt(u64, name[1..], 10) catch 0;
    }
    const o = off orelse return "";
    if (o >= string_table.len) return "";
    return bytes.cstrAt(string_table, o);
}

/// The first section named `name`. `coff_section_header_from_name`.
pub fn sectionByName(string_table: []const u8, sections: []const SectionHeader, name: []const u8) ?usize {
    for (sections, 0..) |*s, i| {
        if (std.mem.eql(u8, sectionName(string_table, s), name)) return i;
    }
    return null;
}
