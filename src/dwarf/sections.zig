//! The debug sections of an image, or of a `.dwo` file, after the RAD Debugger's
//! `dwarf/dwarf_parse_coff.c` (`dw_raw_from_coff_section_table`) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const cursor = @import("cursor.zig");
const elf = @import("../elf/__root__.zig");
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
        for (info.sections, 0..) |*s, i| out.put(info.sectionName(data, i), "", contentOf(s, data));
        return out;
    }

    /// The sections of an ELF image; compressed ones are left out.
    pub fn fromElf(f: *const elf.File) Sections {
        var out: Sections = .{};
        out.putElf(f, "");
        return out;
    }

    fn putElf(out: *Sections, f: *const elf.File, comptime suffix: []const u8) void {
        for (0..f.sectionCount()) |i| {
            const s = f.section(i) orelse continue;
            if (!s.flags.COMPRESSED) out.put(s.name, suffix, s.content(f.data));
        }
    }

    /// The sections of the `.dwo` file `data`, a COFF object as compilers for
    /// Windows write it, or an ELF one; none where it is neither.
    pub fn fromDwo(data: []const u8) Sections {
        var out: Sections = .{};
        if (elf.checkMagic(data)) {
            const f = elf.File.init(data) catch return out;
            out.putElf(&f, ".dwo");
            return out;
        }
        const h = bytes.readAt(std.coff.Header, data, 0) orelse return out;
        // a symbol is 18 bytes; the strings follow the last
        const strings = bytes.clampedSlice(data, @as(u64, h.pointer_to_symbol_table) + 18 * @as(u64, h.number_of_symbols), data.len);
        const first = @sizeOf(std.coff.Header) + @as(u64, h.size_of_optional_header);
        for (0..h.number_of_sections) |i| {
            const s = bytes.readAt(pe.coff.SectionHeader, data, first + i * @sizeOf(pe.coff.SectionHeader)) orelse break;
            out.put(pe.coff.sectionName(strings, &s), ".dwo", contentOf(&s, data));
        }
        return out;
    }

    fn put(out: *Sections, name: []const u8, comptime suffix: []const u8, content: []const u8) void {
        inline for (names) |f| {
            if (@field(out, f).len == 0 and std.mem.eql(u8, name, ".debug_" ++ f ++ suffix)) @field(out, f) = content;
        }
    }

    /// Whether there is what every DWARF reader starts from.
    pub fn hasInfo(s: *const Sections) bool {
        return s.info.len != 0 and s.abbrev.len != 0;
    }
};

/// The bytes of the section `s` in the file `data`.
pub fn contentOf(s: *const pe.coff.SectionHeader, data: []const u8) []const u8 {
    // the file pads a section past its size with zeros
    const size = if (s.virtual_size != 0) @min(s.virtual_size, s.size_of_raw_data) else s.size_of_raw_data;
    return bytes.clampedSlice(data, s.pointer_to_raw_data, @as(u64, s.pointer_to_raw_data) + size);
}

/// Entry `index`, of `size` bytes, of a table that starts at `base`.
pub fn tableEntry(section: []const u8, base: u64, index: u64, size: u8) ?u64 {
    const off = std.math.add(u64, base, std.math.mul(u64, index, size) catch return null) catch return null;
    if (off >= section.len) return null;
    var c: cursor.Cursor = .at(section, off);
    return c.sized(size) catch null;
}
