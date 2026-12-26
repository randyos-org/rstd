//! A module's C13 data as a stream of sub-sections, and what is read from
//! it: line arrays, inlinee lines and the lookups over them. Ported from
//! the RAD Debugger's `codeview/codeview_parse.c` (C13 stream, C13 parse,
//! accelerators) at d33d0a49 (MIT; Epic Games Tools). The reference's
//! stream can chain blocks and carry an index, which only its linker makes;
//! here a stream is the one block a module has.

const std = @import("std");
const bytes = @import("../bytes.zig");
const kinds = @import("kinds.zig");
const c13 = @import("c13.zig");

const readAt = bytes.readAt;
const Allocator = std.mem.Allocator;

/// `CV_C13Stream`: complete sub-sections without the signature, and the
/// kinds to skip (bits by `SubSectionKind.index`).
pub const Stream = struct {
    data: []const u8 = "",
    ignored_kinds: u32 = 0,

    /// The stream of C13 data without its signature, null where a
    /// sub-section is cut short (`cv_c13_stream_from_data_c13_checked`).
    pub fn fromC13(data: []const u8) ?Stream {
        var it: Iter = .{ .stream = .{ .data = data }, .block = data, .started = true };
        while (it.nextRaw()) {}
        if (it.malformed) return null;
        return .{ .data = data };
    }

    /// The stream of C13 data that starts with its signature
    /// (`cv_c13_stream_from_data_checked`).
    pub fn fromData(data: []const u8) ?Stream {
        if (data.len < 4 or c13.streamSignature(data) != .c13) return null;
        return fromC13(data[4..]);
    }

    /// `cv_c13_stream_ignore_kind`.
    pub fn ignoreKind(s: *Stream, kind: c13.SubSectionKind) void {
        s.ignored_kinds |= @as(u32, 1) << @intCast(kind.index());
    }

    /// The first sub-section of `kind` (`cv_c13_stream_find_first`).
    pub fn findFirst(s: Stream, kind: c13.SubSectionKind) ?[]const u8 {
        var it = s.iter();
        if (!it.nextKind(kind)) return null;
        return it.data;
    }

    /// `cv_c13_stream_string_table`.
    pub fn stringTable(s: Stream) []const u8 {
        return s.findFirst(.string_table) orelse "";
    }

    /// `cv_c13_stream_file_chksms`.
    pub fn fileChksms(s: Stream) []const u8 {
        return s.findFirst(.file_chksms) orelse "";
    }

    /// `cv_c13_stream_iter_init`.
    pub fn iter(s: Stream) Iter {
        return .{ .stream = s };
    }
};

/// The sub-sections of a stream (`CV_C13StreamIter`).
pub const Iter = struct {
    stream: Stream,
    block: []const u8 = "",
    started: bool = false,
    cursor: u64 = 0,
    malformed: bool = false,
    kind: c13.SubSectionKind = @fromBackingInt(0),
    data: []const u8 = "",
    /// Where `data` starts in the block.
    data_offset: u64 = 0,

    /// Moves to the stream's block, false once it has been visited
    /// (`cv_c13_stream_iter_next_block`).
    pub fn nextBlock(it: *Iter) bool {
        if (it.malformed) return false;
        it.block = "";
        it.cursor = 0;
        if (it.started) return false;
        it.started = true;
        it.block = it.stream.data;
        return true;
    }

    /// The next sub-section of the block, ignored ones included
    /// (`cv_c13_stream_iter_next_raw`).
    pub fn nextRaw(it: *Iter) bool {
        if (it.malformed) return false;
        var truncated = false;
        const sub = c13.subSectionFromData(it.block, it.cursor, &truncated) orelse {
            it.malformed = truncated;
            return false;
        };
        if (sub.truncated) {
            it.malformed = true;
            return false;
        }
        it.cursor = sub.next_offset;
        it.kind = sub.kind;
        it.data = sub.data;
        it.data_offset = sub.data_offset;
        return true;
    }

    /// The next sub-section not ignored (`cv_c13_stream_iter_next`).
    pub fn next(it: *Iter) bool {
        while (it.nextRaw()) {
            const k = @backingInt(it.kind);
            if (k & c13.sub_section_ignore_flag != 0) continue;
            const bit = @as(u32, 1) << @intCast(it.kind.index());
            if (it.stream.ignored_kinds & bit != 0) continue;
            return true;
        }
        return false;
    }

    /// The next sub-section of `kind`, across blocks
    /// (`cv_c13_stream_iter_next_kind`).
    pub fn nextKind(it: *Iter, kind: c13.SubSectionKind) bool {
        while (true) {
            while (it.next()) if (it.kind == kind) return true;
            if (!it.nextBlock()) return false;
        }
    }
};

/// One file's checksum record in a FileChksms sub-section (`CV_Checksum`).
pub const ChecksumEntry = struct {
    header: c13.Checksum,
    value: []const u8,
};

/// The checksums of a FileChksms sub-section, up to the first that does
/// not fit (`cv_parse_checksum_data`).
pub fn parseChecksumData(gpa: Allocator, list: *std.ArrayList(ChecksumEntry), data: []const u8) Allocator.Error!void {
    var cursor: u64 = 0;
    while (cursor < data.len) {
        const c = c13.checksumFromData(data, cursor) orelse break;
        try list.append(gpa, .{ .header = c.header, .value = c.value });
        cursor = c.next_offset;
    }
}

/// The names of the files whose checksums are listed
/// (`cv_c13_collect_source_file_names`), as slices of `string_data`.
pub fn collectSourceFileNames(gpa: Allocator, checksums: []const ChecksumEntry, string_data: []const u8) Allocator.Error![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    for (checksums) |c| {
        const name = c13.nameFromStringTable(string_data, c.header.name_off) orelse continue;
        try out.append(gpa, name);
    }
    return out.toOwnedSlice(gpa);
}

/// `CV_C13LinesHeader`: one block of a Lines sub-section, with offsets
/// into the module's C13 data.
pub const LinesHeader = struct {
    header_off: u64,
    sec_idx: u64,
    sec_off_lo: u64,
    sec_off_hi: u64,
    file_off: u64,
    line_count: u64,
    col_count: u64,
    line_array_off: u64,
    col_array_off: u64,
};

/// The blocks of the Lines sub-section at `ss_range` of `c13_data`
/// (`cv_c13_lines_from_sub_sections`).
pub fn linesFromSubSections(gpa: Allocator, list: *std.ArrayList(LinesHeader), c13_data: []const u8, ss_range: bytes.Range) Allocator.Error!void {
    var it = c13.LinesIter.init(ss_range.of(c13_data));
    while (it.next()) {
        try list.append(gpa, .{
            .header_off = ss_range.min,
            .sec_idx = it.header.sec,
            .sec_off_lo = it.header.sec_off,
            .sec_off_hi = @as(u64, it.header.sec_off) + it.header.len,
            .file_off = it.file.file_off,
            .line_count = it.file.num_lines,
            .col_count = it.col_count,
            .line_array_off = ss_range.min + it.line_array_off,
            .col_array_off = ss_range.min + it.col_array_off,
        });
    }
}

/// `CV_LineArray`: a file's lines in one block; `voffs` has one more entry
/// than `line_nums`, the end of the last line. `col_nums` holds a start and
/// an end per line where the block has columns.
pub const LineArray = struct {
    file_off: u32 = 0,
    voffs: []u64 = &.{},
    line_nums: []u32 = &.{},
    col_nums: []u16 = &.{},

    pub fn lineCount(l: LineArray) u64 {
        return l.line_nums.len;
    }

    pub fn colCount(l: LineArray) u64 {
        return l.col_nums.len / 2;
    }

    pub fn deinit(l: *LineArray, gpa: Allocator) void {
        gpa.free(l.voffs);
        gpa.free(l.line_nums);
        gpa.free(l.col_nums);
        l.* = .{};
    }
};

/// The lines of a block, made virtual offsets with `sec_base`, the
/// section's virtual offset (`cv_c13_line_array_from_data`). The header
/// comes from `linesFromSubSections` over the same data, so its arrays fit.
pub fn lineArrayFromData(gpa: Allocator, c13_data: []const u8, sec_base: u64, h: LinesHeader) Allocator.Error!LineArray {
    var result: LineArray = .{ .file_off = @truncate(h.file_off) };
    errdefer result.deinit(gpa);
    result.voffs = try gpa.alloc(u64, @intCast(h.line_count + 1));
    result.line_nums = try gpa.alloc(u32, @intCast(h.line_count));
    for (result.line_nums, 0..) |*num, i| {
        const line = readAt(c13.Line, c13_data, h.line_array_off + i * @sizeOf(c13.Line)) orelse std.mem.zeroes(c13.Line);
        result.voffs[i] = sec_base + h.sec_off_lo + line.off;
        num.* = line.lineNumber();
    }
    result.voffs[@intCast(h.line_count)] = sec_base + h.sec_off_hi;
    if (h.col_count != 0) {
        result.col_nums = try gpa.alloc(u16, @intCast(2 * h.col_count));
        for (result.col_nums, 0..) |*c, i| c.* = readAt(u16, c13_data, h.col_array_off + i * 2) orelse 0;
    }
    return result;
}

/// The records of every InlineeLines sub-section
/// (`cv_c13_inlinee_lines_from_sub_sections`).
pub fn inlineeLinesFromSubSections(gpa: Allocator, list: *std.ArrayList(c13.InlineeLinesParsed), stream: Stream) Allocator.Error!void {
    var it = stream.iter();
    while (it.nextKind(.inlinee_lines)) {
        var in = c13.InlineeIter.init(it.data);
        while (in.next()) try list.append(gpa, in.v);
    }
}

/// `CV_Line`.
pub const Line = struct {
    voff: u64,
    file_off: u32,
    line_num: u32,
    col_num: u16,
};

/// `CV_LinesAccel`: every line of a module, ordered by address.
pub const LinesAccel = struct {
    map: []Line,

    /// `cv_c13_make_lines_accel`.
    pub fn init(gpa: Allocator, lines: []const LineArray) Allocator.Error!LinesAccel {
        var total: usize = 0;
        for (lines) |l| if (l.line_nums.len != 0) {
            total += l.line_nums.len + 1;
        };
        const map = try gpa.alloc(Line, total);
        var i: usize = 0;
        for (lines) |l| {
            if (l.line_nums.len == 0) continue;
            for (l.line_nums, 0..) |num, v| {
                map[i] = .{
                    .voff = l.voffs[v],
                    .file_off = l.file_off,
                    .line_num = num,
                    .col_num = if (v < l.colCount()) l.col_nums[2 * v] else 0,
                };
                i += 1;
            }
            map[i] = .{ .voff = l.voffs[l.line_nums.len], .file_off = l.file_off, .line_num = 0, .col_num = 0 };
            i += 1;
        }
        std.sort.pdq(Line, map, {}, lessByVoff);
        return .{ .map = map };
    }

    pub fn deinit(a: *LinesAccel, gpa: Allocator) void {
        gpa.free(a.map);
        a.* = undefined;
    }

    /// The lines at the address nearest below or at `voff`
    /// (`cv_line_from_voff`); empty where none covers it.
    pub fn lineFromVoff(a: LinesAccel, voff: u64) []const Line {
        var idx = nearestLine(a.map, voff) orelse return &.{};
        const near = a.map[idx].voff;
        while (idx > 0 and a.map[idx - 1].voff == near) idx -= 1;
        var end = idx;
        while (end < a.map.len and a.map[end].voff == near) end += 1;
        return a.map[idx..end];
    }
};

fn lessByVoff(_: void, a: Line, b: Line) bool {
    return a.voff < b.voff;
}

/// The last entry at or below `value`, null outside the map
/// (`cv_nearest_line`).
pub fn nearestLine(arr: []const Line, value: u64) ?usize {
    if (arr.len > 1 and arr[0].voff <= value and value < arr[arr.len - 1].voff) {
        var l: usize = 0;
        var r: usize = arr.len;
        while (l < r) {
            const m = l + (r - l) / 2;
            if (arr[m].voff <= value) l = m + 1 else r = m;
        }
        return l - 1;
    }
    if (arr.len == 1 and arr[0].voff == value) return 0;
    return null;
}

/// `CV_InlineeLinesAccel`: inlinee records by the inlinee's id; the first
/// record of an id is kept, as DIA does.
pub const InlineeLinesAccel = struct {
    map: std.AutoHashMapUnmanaged(kinds.ItemId, *const c13.InlineeLinesParsed) = .empty,

    /// `cv_c13_make_inlinee_lines_accel`.
    pub fn init(gpa: Allocator, inlinee_lines: []const c13.InlineeLinesParsed) Allocator.Error!InlineeLinesAccel {
        var a: InlineeLinesAccel = .{};
        errdefer a.deinit(gpa);
        for (inlinee_lines) |*p| _ = try a.push(gpa, p);
        return a;
    }

    pub fn deinit(a: *InlineeLinesAccel, gpa: Allocator) void {
        a.map.deinit(gpa);
    }

    /// Adds a record, false where its id is already there
    /// (`cv_c13_inlinee_lines_accel_push`).
    pub fn push(a: *InlineeLinesAccel, gpa: Allocator, parsed: *const c13.InlineeLinesParsed) Allocator.Error!bool {
        const gop = try a.map.getOrPut(gpa, parsed.inlinee);
        if (gop.found_existing) return false;
        gop.value_ptr.* = parsed;
        return true;
    }

    /// `cv_c13_inlinee_lines_accel_find`.
    pub fn find(a: InlineeLinesAccel, inlinee: kinds.ItemId) ?*const c13.InlineeLinesParsed {
        return a.map.get(inlinee);
    }
};
