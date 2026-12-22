//! Decoding an inline site's binary annotations into code ranges, files and
//! lines. Ported from the RAD Debugger's `codeview/codeview_parse.c`
//! (`cv_c13_inline_site_decoder_*`, `cv_c13_parse_inline_binary_annots`)
//! at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const info = @import("info.zig");
const sym = @import("sym.zig");
const c13 = @import("c13.zig");
const c13_stream = @import("c13_stream.zig");

const Range = bytes.Range;
const Allocator = std.mem.Allocator;
const max_u32: u64 = std.math.maxInt(u32);
const max_u64: u64 = std.math.maxInt(u64);

/// `CV_C13InlineSiteDecoderStepFlags`.
pub const StepFlags = struct {
    pub const emit_range: u32 = 1 << 0;
    pub const extend_last_range: u32 = 1 << 1;
    pub const emit_file: u32 = 1 << 2;
    pub const emit_line: u32 = 1 << 3;
    pub const @"error": u32 = 1 << 4;
};

/// `CV_C13InlineSiteDecoderStep`: what one step found.
pub const Step = struct {
    flags: u32 = 0,
    range: Range = .{},
    line_voff: u64 = 0,
    line_voff_end: u64 = 0,
    ln: u64 = 0,
    cn: u64 = 0,
    file_off: u32 = 0,
};

/// `CV_C13InlineSiteDecoder`: the state of the annotations read so far.
pub const Decoder = struct {
    cursor: u64 = 0,
    parent_voff: u64,
    /// The start of each separated code chunk (MSVC PGO), for
    /// `change_code_offset_base`.
    separated_code_voffs: []const u64 = &.{},
    code_offset_base: u64,
    code_chunk_changed: bool = true,
    @"error": bool = false,
    range_kind: sym.InlineRangeKind = .expr,
    code_length: u32 = 0,
    code_offset: u32 = 0,
    file_off: u32,
    ln: i32,
    cn: i32 = 1,
    code_offset_lo: u64 = 0,
    code_offset_changed: bool = false,
    code_offset_lo_changed: bool = false,
    code_length_changed: bool = false,
    ln_changed: bool = true,
    file_off_changed: bool = false,
    last_range: Range = .{},
    file_count: u32 = 0,
    file_last_range: Range = .{},
    file_line_count: u64 = 0,
    file_last_ln: u64 = 0,

    /// `cv_c13_inline_site_decoder_init`.
    pub fn init(file_off: u32, first_source_ln: u32, parent_voff: u64) Decoder {
        return .{
            .parent_voff = parent_voff,
            .code_offset_base = parent_voff,
            .file_off = file_off,
            .ln = @bitCast(first_source_ln),
        };
    }

    fn readU32(d: *Decoder, annots: []const u8, out: *u32) bool {
        const n = info.decodeInlineAnnotU32(annots, d.cursor, out);
        d.cursor += n;
        return n != 0;
    }

    fn readS32(d: *Decoder, annots: []const u8, out: *i32) bool {
        const n = info.decodeInlineAnnotS32(annots, d.cursor, out);
        d.cursor += n;
        return n != 0;
    }

    fn bad(d: *Decoder, annots: []const u8) Step {
        d.@"error" = true;
        d.cursor = annots.len;
        return .{ .flags = StepFlags.@"error" };
    }

    /// Reads annotations up to the next one that emits something; a step
    /// with no flags is the end (`cv_c13_inline_site_decoder_step`).
    pub fn step(d: *Decoder, annots: []const u8) Step {
        var result: Step = .{};
        while (d.cursor < annots.len and result.flags == 0) {
            var op: u32 = 0;
            if (!d.readU32(annots, &op)) return d.bad(annots);
            switch (op) {
                @backingInt(sym.InlineBinaryAnnotation.null) => {
                    d.cursor = annots.len;
                    // the last run: a range with the code bytes left over
                    d.code_length = d.code_offset -% @as(u32, @truncate(d.code_offset_lo));
                    d.code_length_changed = true;
                },
                @backingInt(sym.InlineBinaryAnnotation.code_offset) => {
                    if (!d.readU32(annots, &d.code_offset)) return d.bad(annots);
                    d.code_offset_lo = d.code_offset;
                    d.code_offset_lo_changed = true;
                    d.code_offset_changed = true;
                },
                @backingInt(sym.InlineBinaryAnnotation.change_code_offset_base) => {
                    // MSVC PGO starts new offsets in the chosen chunk; file, line and column stay
                    var chunk: u32 = 0;
                    if (!d.readU32(annots, &chunk)) return d.bad(annots);
                    if (chunk > d.separated_code_voffs.len) return d.bad(annots);
                    const base = if (chunk == 0) d.parent_voff else d.separated_code_voffs[chunk - 1];
                    if (base == max_u64) return d.bad(annots);
                    d.code_offset_base = base;
                    d.code_offset = 0;
                    d.code_offset_lo = 0;
                    d.code_length = 0;
                    d.code_offset_changed = false;
                    d.code_offset_lo_changed = false;
                    d.code_length_changed = false;
                    d.code_chunk_changed = true;
                    d.ln_changed = true;
                    // ends the previous line sequence even in the same file
                    d.file_off_changed = true;
                },
                @backingInt(sym.InlineBinaryAnnotation.change_code_offset) => {
                    var delta: u32 = 0;
                    if (!d.readU32(annots, &delta)) return d.bad(annots);
                    d.code_offset +%= delta;
                    d.markCodeOffsetLo();
                    d.code_offset_changed = true;
                },
                @backingInt(sym.InlineBinaryAnnotation.change_code_length) => {
                    d.code_length = 0;
                    if (!d.readU32(annots, &d.code_length)) return d.bad(annots);
                    d.code_length_changed = true;
                },
                @backingInt(sym.InlineBinaryAnnotation.change_file) => {
                    const old = d.file_off;
                    if (!d.readU32(annots, &d.file_off)) return d.bad(annots);
                    d.file_off_changed = old != d.file_off;
                    // a code sequence may run on across a file change, so the range is emitted
                    d.code_length_changed = d.file_off_changed;
                },
                @backingInt(sym.InlineBinaryAnnotation.change_line_offset) => {
                    var delta: i32 = 0;
                    if (!d.readS32(annots, &delta)) return d.bad(annots);
                    d.ln +%= delta;
                    d.ln_changed = true;
                },
                @backingInt(sym.InlineBinaryAnnotation.change_code_offset_and_line_offset) => {
                    var both: u32 = 0;
                    if (!d.readU32(annots, &both)) return d.bad(annots);
                    d.code_offset +%= both & 0xf;
                    d.ln +%= info.inlineAnnotSignedFromUnsignedOperand(both >> 4);
                    d.markCodeOffsetLo();
                    d.code_offset_changed = true;
                    d.ln_changed = true;
                },
                @backingInt(sym.InlineBinaryAnnotation.change_code_length_and_code_offset) => {
                    var delta: u32 = 0;
                    if (!d.readU32(annots, &d.code_length)) return d.bad(annots);
                    if (!d.readU32(annots, &delta)) return d.bad(annots);
                    d.code_offset +%= delta;
                    d.markCodeOffsetLo();
                    d.code_offset_changed = true;
                    d.code_length_changed = true;
                },
                // line end deltas, range kinds and columns are refused, as the reference does
                else => return d.bad(annots),
            }

            const line_code_offset: u64 = d.code_offset;
            if (d.code_length_changed) {
                const hi = @as(u64, d.code_offset) + d.code_length;
                if (hi > max_u32 or hi > max_u64 - d.code_offset_base) return d.bad(annots);
                if (!d.code_chunk_changed and d.last_range.max == d.code_offset_base + d.code_offset_lo) {
                    // the last range runs on over this sequence
                    d.last_range.max = d.code_offset_base + hi;
                    result.flags |= StepFlags.extend_last_range;
                    result.range = d.last_range;
                } else {
                    d.last_range = .{ .min = d.code_offset_base + d.code_offset_lo, .max = d.code_offset_base + hi };
                    d.file_last_range = d.last_range;
                    result.flags |= StepFlags.emit_range;
                    result.range = d.last_range;
                }
                d.code_offset_lo = hi;
                d.code_offset +%= d.code_length;
                d.code_offset_lo_changed = false;
                d.code_length_changed = false;
                d.code_length = 0;
                d.code_chunk_changed = false;
            }
            if (d.file_off_changed or d.file_count == 0) {
                result.flags |= StepFlags.emit_file;
                result.file_off = d.file_off;
                d.file_last_range = d.last_range;
                d.file_off_changed = false;
                d.file_count += 1;
                d.file_line_count = 0;
            }
            if (d.code_offset_changed and d.ln_changed) {
                const ln: u64 = @bitCast(@as(i64, d.ln));
                if (d.file_line_count == 0 or d.file_last_ln != ln) {
                    result.flags |= StepFlags.emit_line;
                    result.ln = ln;
                    result.cn = @bitCast(@as(i64, d.cn));
                    if (line_code_offset > max_u64 - d.code_offset_base) return d.bad(annots);
                    result.line_voff = d.code_offset_base + line_code_offset;
                    result.line_voff_end = d.last_range.max;
                    d.file_line_count += 1;
                    d.file_last_ln = ln;
                }
                d.code_offset_changed = false;
                d.ln_changed = false;
            }
        }
        return result;
    }

    fn markCodeOffsetLo(d: *Decoder) void {
        if (!d.code_offset_lo_changed) {
            d.code_offset_lo = d.code_offset;
            d.code_offset_lo_changed = true;
        }
    }
};

/// `CV_InlineBinaryAnnotsParsed`: an inline site's lines, per file, and
/// its code ranges.
pub const AnnotsParsed = struct {
    lines: []c13_stream.LineArray = &.{},
    code_ranges: []Range = &.{},

    pub fn deinit(p: *AnnotsParsed, gpa: Allocator) void {
        for (p.lines) |*l| l.deinit(gpa);
        gpa.free(p.lines);
        gpa.free(p.code_ranges);
        p.* = .{};
    }
};

const SourceFile = struct {
    checksum_off: u32,
    voffs: std.ArrayList(u64) = .empty,
    lns: std.ArrayList(u32) = .empty,
    last_code_range: Range = .{},
};

/// The lines and code ranges of an inline site whose inlinee record is
/// `inlinee` and whose parent starts at `parent_voff`; empty where the
/// annotations are bad (`cv_c13_parse_inline_binary_annots`).
pub fn parseInlineBinaryAnnots(gpa: Allocator, parent_voff: u64, inlinee: c13.InlineeLinesParsed, annots: []const u8, separated_code_voffs: []const u64) Allocator.Error!AnnotsParsed {
    var ranges: std.ArrayList(Range) = .empty;
    defer ranges.deinit(gpa);
    var files: std.ArrayList(SourceFile) = .empty;
    defer {
        for (files.items) |*f| {
            f.voffs.deinit(gpa);
            f.lns.deinit(gpa);
        }
        files.deinit(gpa);
    }
    var d = Decoder.init(inlinee.file_off, inlinee.first_source_ln, parent_voff);
    d.separated_code_voffs = separated_code_voffs;
    while (true) {
        const s = d.step(annots);
        if (d.@"error" or s.flags & StepFlags.@"error" != 0) return .{};
        if (s.flags == 0) break;
        const ranged = s.flags & (StepFlags.emit_range | StepFlags.extend_last_range) != 0;
        if (s.flags & StepFlags.emit_range != 0) try ranges.append(gpa, s.range);
        if (s.flags & StepFlags.extend_last_range != 0 and ranges.items.len != 0) ranges.items[ranges.items.len - 1] = s.range;
        // a file change can also end the sequence before it
        if (files.items.len != 0 and ranged) files.items[files.items.len - 1].last_code_range = s.range;
        if (s.flags & StepFlags.emit_file != 0) try files.append(gpa, .{ .checksum_off = s.file_off });
        if (s.flags & StepFlags.emit_line != 0 and files.items.len != 0) {
            const f = &files.items[files.items.len - 1];
            if (ranged) f.last_code_range = s.range;
            try f.voffs.append(gpa, s.line_voff);
            try f.lns.append(gpa, @truncate(s.ln));
        }
    }
    var result: AnnotsParsed = .{};
    errdefer result.deinit(gpa);
    result.lines = try gpa.alloc(c13_stream.LineArray, files.items.len);
    for (result.lines) |*l| l.* = .{};
    for (files.items, result.lines) |*f, *l| {
        l.file_off = f.checksum_off;
        if (f.lns.items.len == 0) continue;
        try f.voffs.append(gpa, f.last_code_range.max);
        l.voffs = try f.voffs.toOwnedSlice(gpa);
        l.line_nums = try f.lns.toOwnedSlice(gpa);
    }
    result.code_ranges = try ranges.toOwnedSlice(gpa);
    return result;
}
