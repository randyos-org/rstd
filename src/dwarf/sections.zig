//! The debug sections of an image, after the RAD Debugger's
//! `dwarf/dwarf_parse_coff.c` (`dw_raw_from_coff_section_table`) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const pe = @import("../pe/__root__.zig");

/// Each section's bytes, empty where the image has none; a field `x` is
/// the section `.debug_x`.
pub const Sections = struct {
    info: []const u8 = "",
    /// DWARF 4's, of the units that hold a type each.
    types: []const u8 = "",
    abbrev: []const u8 = "",
    str: []const u8 = "",
    str_offsets: []const u8 = "",
    line: []const u8 = "",
    line_str: []const u8 = "",
    addr: []const u8 = "",
    ranges: []const u8 = "",
    rnglists: []const u8 = "",
    loc: []const u8 = "",
    loclists: []const u8 = "",

    const names = @typeInfo(Sections).@"struct".field_names;

    /// The sections of the PE image `data`, whose headers `info` are; the
    /// first of a name counts.
    pub fn fromPe(info: *const pe.BinInfo, data: []const u8) Sections {
        var out: Sections = .{};
        for (info.sections, 0..) |s, i| {
            const name = info.sectionName(data, i);
            // the file pads a section past its size with zeros
            const size = if (s.virtual_size != 0) @min(s.virtual_size, s.size_of_raw_data) else s.size_of_raw_data;
            const content = bytes.clampedSlice(data, s.pointer_to_raw_data, @as(u64, s.pointer_to_raw_data) + size);
            inline for (names) |f| {
                if (@field(out, f).len == 0 and std.mem.eql(u8, name, ".debug_" ++ f)) @field(out, f) = content;
            }
        }
        return out;
    }

    /// Whether there is what every DWARF reader starts from.
    pub fn hasInfo(s: *const Sections) bool {
        return s.info.len != 0 and s.abbrev.len != 0;
    }
};
