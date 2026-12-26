//! CodeView's C13 line information: the sub-sections of a module's C13
//! data, file checksums, line blocks and inlinee lines, with the raw readers
//! and iterators over them. Ported from the RAD Debugger's
//! `codeview/codeview.h` (C13 types) and `codeview/codeview_parse.c` (C13
//! raw helpers and iterators) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const kinds = @import("kinds.zig");

const readAt = bytes.readAt;

/// `CV_C13SubSectionKind_IgnoreFlag`.
pub const sub_section_ignore_flag: u32 = 0x80000000;

/// `CV_C13SubSectionKind`.
pub const SubSectionKind = enum(u32) {
    symbols = 0xF1,
    lines = 0xF2,
    string_table = 0xF3,
    file_chksms = 0xF4,
    frame_data = 0xF5,
    inlinee_lines = 0xF6,
    cross_scope_imports = 0xF7,
    cross_scope_exports = 0xF8,
    il_lines = 0xF9,
    func_md_token_map = 0xFA,
    type_md_token_map = 0xFB,
    merged_assembly_input = 0xFC,
    coff_symbol_rva = 0xFD,
    xfg_hash_type = 0xFF,
    xfg_hash_virtual = 0x100,
    global_refs = 0xCAFE,
    _,

    /// `cv_c13_sub_section_idx_from_kind`: 1 and up in the X-list's order,
    /// 0 for a kind not in it.
    pub fn index(k: SubSectionKind) u32 {
        const all = std.enums.values(SubSectionKind);
        for (all, 1..) |v, i| if (v == k) return @intCast(i);
        return 0;
    }
};

/// `CV_C13SubSectionHeader`.
pub const SubSectionHeader = extern struct {
    kind: SubSectionKind align(1),
    size: u32 align(1),
};

/// `CV_C13ChecksumKind`.
pub const ChecksumKind = enum(u8) { null, md5, sha1, sha256, _ };

/// `CV_C13Checksum`; then `len` bytes of checksum, padded to 4.
pub const Checksum = extern struct {
    name_off: u32 align(1),
    len: u8 align(1),
    kind: ChecksumKind align(1),
};

/// `CV_C13SubSecLinesFlags`.
pub const lines_flag_has_columns: u16 = 1 << 0;

/// `CV_C13SubSecLinesHeader`.
pub const SubSecLinesHeader = extern struct {
    sec_off: u32 align(1),
    sec: kinds.SectionIndex align(1),
    flags: u16 align(1),
    len: u32 align(1),
};

/// `CV_C13File`: a block of a lines sub-section, followed by `num_lines`
/// lines and, with columns, as many column pairs.
pub const File = extern struct {
    file_off: u32 align(1),
    num_lines: u32 align(1),
    block_size: u32 align(1),
};

/// `CV_C13Line`; `CV_C13LineFlags_Extract_*` are the methods.
pub const Line = extern struct {
    off: u32 align(1),
    flags: u32 align(1),

    pub fn lineNumber(l: Line) u32 {
        return l.flags & 0xffffff;
    }
    pub fn deltaToEnd(l: Line) u32 {
        return (l.flags >> 24) & 0x7f;
    }
    pub fn statement(l: Line) bool {
        return (l.flags >> 31) & 1 != 0;
    }
};

/// `CV_C13Column`.
pub const Column = extern struct {
    start: u16 align(1),
    end: u16 align(1),
};

/// `CV_C13FrameDataFlags`.
pub const FrameDataFlags = struct {
    pub const has_structured_exception_handling: u32 = 1 << 0;
    pub const has_exception_handling: u32 = 1 << 1;
    pub const has_is_func_start: u32 = 1 << 2;
};

/// `CV_C13FrameData`.
pub const FrameData = extern struct {
    start_voff: u32 align(1),
    code_size: u32 align(1),
    local_size: u32 align(1),
    params_size: u32 align(1),
    max_stack_size: u32 align(1),
    frame_func: u32 align(1),
    prolog_size: u16 align(1),
    saved_reg_size: u16 align(1),
    flags: u32 align(1),
};

/// `CV_C13InlineeLinesSig`.
pub const InlineeLinesSig = enum(u32) { normal, extra_files, _ };

/// `CV_C13InlineeSourceLineHeader`; with `extra_files`, followed by a
/// count and that many file offsets.
pub const InlineeSourceLineHeader = extern struct {
    inlinee: kinds.ItemId align(1),
    file_off: u32 align(1),
    first_source_ln: u32 align(1),
};

/// `CV_C13SubSection`: one sub-section as read.
pub const SubSection = struct {
    kind: SubSectionKind = @fromBackingInt(0),
    declared_size: u32 = 0,
    data_offset: u64 = 0,
    data: []const u8 = "",
    next_offset: u64 = 0,
    truncated: bool = false,
};

/// `CV_C13FileInfo`.
pub const FileInfo = struct {
    name: []const u8 = "",
    checksum_kind: ChecksumKind = .null,
    checksum: []const u8 = "",
};

/// `CV_C13InlineeLinesParsed`; `extra_files` is the raw array of file
/// offsets (`extra_file_count` of them, four bytes each).
pub const InlineeLinesParsed = struct {
    inlinee: kinds.ItemId = 0,
    file_off: u32 = 0,
    file_name: []const u8 = "",
    checksum_kind: ChecksumKind = .null,
    checksum: []const u8 = "",
    first_source_ln: u32 = 0,
    extra_file_count: u32 = 0,
    extra_files: []const u8 = "",
};

fn alignPad(x: u64, a: u64) u64 {
    return (a - (x % a)) % a;
}

/// The signature at the start of C13 data, 0 when it is too short
/// (`cv_c13_stream_signature_from_data`).
pub fn streamSignature(data: []const u8) kinds.Signature {
    return readAt(kinds.Signature, data, 0) orelse @fromBackingInt(0);
}

/// The sub-section at `offset`, or null; a null where bytes remain says the
/// header is cut short through `truncated` (`cv_c13_sub_section_from_data`).
pub fn subSectionFromData(data: []const u8, offset: u64, truncated: *bool) ?SubSection {
    const header = readAt(SubSectionHeader, data, offset) orelse {
        truncated.* = offset != data.len;
        return null;
    };
    const data_offset = offset + @sizeOf(SubSectionHeader);
    const size = @min(header.size, data.len - data_offset);
    const end = data_offset + size;
    const pad = alignPad(end, kinds.c13_sub_section_align);
    truncated.* = size != header.size;
    return .{
        .kind = header.kind,
        .declared_size = header.size,
        .data_offset = data_offset,
        .data = data[@intCast(data_offset)..@intCast(end)],
        .next_offset = if (pad <= data.len - end) end + pad else data.len,
        .truncated = size != header.size,
    };
}

/// One file checksum read from a FileChksms sub-section.
pub const ChecksumRead = struct {
    header: Checksum,
    value: []const u8,
    next_offset: u64,
};

/// The checksum at `offset`, null where it does not fit
/// (`cv_c13_checksum_from_data`).
pub fn checksumFromData(data: []const u8, offset: u64) ?ChecksumRead {
    const h = readAt(Checksum, data, offset) orelse return null;
    const start = offset + @sizeOf(Checksum);
    if (h.len > data.len - start) return null;
    const end = start + h.len;
    const pad = alignPad(end, 4);
    return .{
        .header = h,
        .value = data[@intCast(start)..@intCast(end)],
        .next_offset = end + @min(pad, data.len - end),
    };
}

/// The zero-terminated string at `offset` of a string table, null where it
/// starts past the end or has no zero (`cv_c13_name_from_string_table`).
pub fn nameFromStringTable(data: []const u8, offset: u64) ?[]const u8 {
    if (offset >= data.len) return null;
    const rest = data[@intCast(offset)..];
    const end = std.mem.findScalar(u8, rest, 0) orelse return null;
    return rest[0..end];
}

/// The name and checksum of the file whose checksum is at `offset`
/// (`cv_c13_file_info_from_checksum`).
pub fn fileInfoFromChecksum(checksums: []const u8, strings: []const u8, offset: u64) ?FileInfo {
    const c = checksumFromData(checksums, offset) orelse return null;
    const name = nameFromStringTable(strings, c.header.name_off) orelse return null;
    return .{ .name = name, .checksum_kind = c.header.kind, .checksum = c.value };
}

/// The blocks of a Lines sub-section (`CV_C13LinesIter`).
pub const LinesIter = struct {
    data: []const u8,
    header: SubSecLinesHeader = std.mem.zeroes(SubSecLinesHeader),
    file: File = std.mem.zeroes(File),
    cursor: u64 = @sizeOf(SubSecLinesHeader),
    file_offset: u64 = 0,
    line_array_off: u64 = 0,
    col_array_off: u64 = 0,
    /// Column pairs, one per line, or none.
    col_count: u64 = 0,
    malformed: bool = false,

    /// `cv_c13_lines_iter_init`.
    pub fn init(data: []const u8) LinesIter {
        var it: LinesIter = .{ .data = data };
        if (readAt(SubSecLinesHeader, data, 0)) |h| it.header = h else it.malformed = true;
        return it;
    }

    /// The next block, false at the end or once malformed
    /// (`cv_c13_lines_iter_next`).
    pub fn next(it: *LinesIter) bool {
        if (it.malformed or it.cursor == it.data.len) return false;
        const off = it.cursor;
        const file = readAt(File, it.data, off) orelse return it.fail();
        if (file.block_size < @sizeOf(File) or file.block_size > it.data.len - off) return it.fail();
        const columns = it.header.flags & lines_flag_has_columns != 0;
        const stride: u64 = @sizeOf(Line) + if (columns) @as(u64, @sizeOf(Column)) else 0;
        if (file.num_lines > (file.block_size - @sizeOf(File)) / stride) return it.fail();
        it.file = file;
        it.file_offset = off;
        it.line_array_off = off + @sizeOf(File);
        it.col_array_off = it.line_array_off + @as(u64, file.num_lines) * @sizeOf(Line);
        it.col_count = if (columns) file.num_lines else 0;
        it.cursor = off + file.block_size;
        return true;
    }

    fn fail(it: *LinesIter) bool {
        it.malformed = true;
        return false;
    }
};

/// The records of an InlineeLines sub-section (`CV_C13InlineeIter`).
pub const InlineeIter = struct {
    data: []const u8,
    signature: InlineeLinesSig = .normal,
    cursor: u64 = @sizeOf(InlineeLinesSig),
    record_offset: u64 = 0,
    v: InlineeLinesParsed = .{},
    malformed: bool = false,

    /// `cv_c13_inlinee_iter_init`.
    pub fn init(data: []const u8) InlineeIter {
        var it: InlineeIter = .{ .data = data };
        if (readAt(InlineeLinesSig, data, 0)) |sig| {
            it.signature = sig;
            it.malformed = sig != .normal and sig != .extra_files;
        } else it.malformed = true;
        return it;
    }

    /// The next record, false at the end or once malformed
    /// (`cv_c13_inlinee_iter_next`).
    pub fn next(it: *InlineeIter) bool {
        if (it.malformed or it.cursor == it.data.len) return false;
        const off = it.cursor;
        const header = readAt(InlineeSourceLineHeader, it.data, off) orelse return it.fail();
        var cursor = off + @sizeOf(InlineeSourceLineHeader);
        var v: InlineeLinesParsed = .{
            .inlinee = header.inlinee,
            .file_off = header.file_off,
            .first_source_ln = header.first_source_ln,
        };
        if (it.signature == .extra_files) {
            v.extra_file_count = readAt(u32, it.data, cursor) orelse return it.fail();
            cursor += 4;
            if (v.extra_file_count > (it.data.len - cursor) / 4) return it.fail();
            const n = @as(u64, v.extra_file_count) * 4;
            v.extra_files = it.data[@intCast(cursor)..@intCast(cursor + n)];
            cursor += n;
        }
        it.v = v;
        it.record_offset = off;
        it.cursor = cursor;
        return true;
    }

    fn fail(it: *InlineeIter) bool {
        it.malformed = true;
        return false;
    }
};
