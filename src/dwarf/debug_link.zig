//! The file with an image's debug information that its section
//! `.gnu_debuglink` names, as `objcopy --add-gnu-debuglink` writes it: a
//! name without a folder, zeros up to a multiple of 4, and the CRC-32 of
//! that file (GDB's manual, "Debugging Information in Separate Files").

const std = @import("std");
const bytes = @import("../bytes.zig");
const elf = @import("../elf/__root__.zig");
const pe = @import("../pe/__root__.zig");
const sections = @import("sections.zig");

const Allocator = std.mem.Allocator;

pub const section_name = ".gnu_debuglink";

pub const DebugLink = struct {
    name: []const u8,
    crc: u32,

    /// Reads the section's bytes; null where they do not say, or where the
    /// name is a path.
    pub fn parse(content: []const u8) ?DebugLink {
        const len = std.mem.findScalar(u8, content, 0) orelse return null;
        const name = content[0..len];
        if (len == 0 or std.mem.findAny(u8, name, "/\\:") != null) return null;
        return .{ .name = name, .crc = bytes.readAt(u32, content, std.mem.alignForward(usize, len + 1, 4)) orelse return null };
    }

    /// Whether `data` is the bytes of the file named.
    pub fn matches(l: DebugLink, data: []const u8) bool {
        return std.hash.Crc32.hash(data) == l.crc;
    }
};

/// What the PE or ELF image `image` names, its name in the image's bytes;
/// null where it names none or does not read.
pub fn ofImage(gpa: Allocator, image: []const u8) Allocator.Error!?DebugLink {
    if (elf.checkMagic(image)) {
        const f = elf.File.init(image) catch return null;
        for (0..f.sectionCount()) |i| {
            const s = f.section(i) orelse continue;
            if (std.mem.eql(u8, s.name, section_name)) return .parse(s.content(image));
        }
        return null;
    }
    if (!pe.BinInfo.checkMagic(image)) return null;
    var info = pe.BinInfo.init(gpa, image) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer info.deinit(gpa);
    const i = pe.coff.sectionByName(info.string_table_range.of(image), info.sections, section_name) orelse return null;
    return .parse(sections.contentOf(&info.sections[i], image));
}

test "dwarf: the debug file a section names" {
    const crc = [_]u8{ 0x26, 0x39, 0xF4, 0xCB };
    const link = DebugLink.parse("prog.debug\x00\x00" ++ crc ++ "\x00\x00") orelse return error.NoLink;
    try std.testing.expectEqualStrings("prog.debug", link.name);
    try std.testing.expect(link.matches("123456789"));
    try std.testing.expect(!link.matches("12345678"));
    // four letters and their end take eight bytes
    try std.testing.expect((DebugLink.parse("four\x00\x00\x00\x00" ++ crc) orelse return error.NoLink).crc == link.crc);
    for ([_][]const u8{ "", "name", "\x00\x00\x00\x00" ++ crc, "a/b\x00" ++ crc, "..\\b\x00\x00\x00\x00" ++ crc, "abc\x00\x01\x02\x03" }) |bad| {
        try std.testing.expectEqual(null, DebugLink.parse(bad));
    }
}
