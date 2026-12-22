//! A unit's C13 line info read out: its line blocks as virtual addresses
//! with their files, its inlinees, and the checksums and strings that name
//! the files. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "extract C13
//! line info") and `rdi_from_codeview.h` (`CV2R_C13Info`) at d33d0a49 (MIT;
//! Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const params = @import("params.zig");

const Allocator = std.mem.Allocator;
const c13 = codeview.c13;
const c13_stream = codeview.c13_stream;

/// `CV_C13LinesParsed`: one block of lines of one file.
pub const LinesParsed = struct {
    sec_idx: u32,
    file_off: u32,
    secrel_base_off: u64,
    file_name: []const u8,
    checksum_kind: c13.ChecksumKind,
    checksum: []const u8,
    /// One more than `line_nums`: the end of the last line.
    voffs: []const u64,
    line_nums: []const u32,
    /// A start and an end per line, null where the block has no columns.
    col_nums: ?[]const u16,
};

/// `CV2R_C13Info`.
pub const C13Info = struct {
    lines: []const LinesParsed = &.{},
    inlinees: ?c13_stream.InlineeLinesAccel = null,
    checksums: []const u8 = "",
    strings: []const u8 = "",
};

/// The C13 info of `unit`, empty for one without C13 data. Allocates from
/// `arena`, which the result points into.
pub fn fromUnit(arena: Allocator, unit: *const params.CompUnit, sections: []const params.Section) Allocator.Error!C13Info {
    const stream = unit.c13 orelse return .{};
    var inlinee_list: std.ArrayList(c13.InlineeLinesParsed) = .empty;
    try c13_stream.inlineeLinesFromSubSections(arena, &inlinee_list, stream);
    var info: C13Info = .{
        .checksums = stream.fileChksms(),
        .strings = unit.c13_external_strings orelse stream.stringTable(),
        .inlinees = try .init(arena, inlinee_list.items),
    };
    var lines: std.ArrayList(LinesParsed) = .empty;
    var it = stream.iter();
    while (it.nextKind(.lines)) {
        var lines_it = c13.LinesIter.init(it.data);
        while (lines_it.next()) {
            const sec = lines_it.header.sec;
            if (sec == 0 or sec > sections.len) continue;
            const file = c13.fileInfoFromChecksum(info.checksums, info.strings, lines_it.file.file_off) orelse continue;
            const header: c13_stream.LinesHeader = .{
                .header_off = it.data_offset,
                .sec_idx = sec,
                .sec_off_lo = lines_it.header.sec_off,
                .sec_off_hi = @as(u64, lines_it.header.sec_off) + lines_it.header.len,
                .file_off = lines_it.file.file_off,
                .line_count = lines_it.file.num_lines,
                .col_count = lines_it.col_count,
                .line_array_off = it.data_offset + lines_it.line_array_off,
                .col_array_off = it.data_offset + lines_it.col_array_off,
            };
            const array = try c13_stream.lineArrayFromData(arena, stream.data, sections[sec - 1].voff, header);
            try lines.append(arena, .{
                .sec_idx = sec,
                .file_off = lines_it.file.file_off,
                .secrel_base_off = header.sec_off_lo,
                .file_name = file.name,
                .checksum_kind = file.checksum_kind,
                .checksum = file.checksum,
                .voffs = array.voffs,
                .line_nums = array.line_nums,
                .col_nums = if (array.col_nums.len != 0) array.col_nums else null,
            });
        }
    }
    info.lines = lines.items;
    return info;
}
