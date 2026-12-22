//! The line tables of a unit's inline sites: one per INLINESITE record,
//! in record order, each with a sequence per file the site's binary
//! annotations go through. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "build
//! per-inline-site line tables"; `cv2r_inline_site_decoder_is_valid`) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const model = @import("../../make/model.zig");
const building = @import("../../make/building.zig");
const params = @import("params.zig");
const sepcode = @import("sepcode.zig");
const c13_info = @import("c13_info.zig");
const src_files = @import("src_files.zig");

const Allocator = std.mem.Allocator;
const c13 = codeview.c13;
const Decoder = codeview.InlineSiteDecoder;
const Flags = codeview.inline_site.StepFlags;
const max_u32 = std.math.maxInt(u32);

/// `cv2r_inline_site_decoder_is_valid`: whether the annotations decode to
/// the end without an error, tried on a copy of the decoder.
fn decoderIsValid(decoder: Decoder, annots: []const u8) bool {
    var d = decoder;
    while (true) {
        const step = d.step(annots);
        if (step.flags & Flags.@"error" != 0) return false;
        if (step.flags == 0) return !d.@"error";
    }
}

/// The lines gathered for the file being decoded; `voffs` has one more
/// entry than `line_nums` once there is a line. The reference keeps them
/// in chunks of 8 and joins them; a later chunk's first address replaces
/// the end of the one before, as here.
const Pending = struct {
    voffs: std.ArrayList(u64) = .empty,
    line_nums: std.ArrayList(u32) = .empty,

    fn pushLine(p: *Pending, arena: Allocator, voff: u64, voff_end: u64, ln: u32) Allocator.Error!void {
        if (p.voffs.items.len == 0) {
            try p.voffs.append(arena, voff);
        } else {
            p.voffs.items[p.voffs.items.len - 1] = voff;
        }
        try p.voffs.append(arena, voff_end);
        try p.line_nums.append(arena, ln);
    }

    fn clear(p: *Pending) void {
        p.voffs.clearRetainingCapacity();
        p.line_nums.clearRetainingCapacity();
    }
};

/// Every inline site's line table of `unit`, pushed into `line_tables`;
/// the first, null where the unit has no inline sites.
pub fn build(
    arena: Allocator,
    line_tables: *model.LineTableChunkList,
    unit: *const params.CompUnit,
    info: *const c13_info.C13Info,
    sections: []const params.Section,
    map: *const src_files.Map,
) Allocator.Error!?*model.LineTable {
    var first: ?*model.LineTable = null;
    const sep_map: sepcode.Map = try .init(arena, unit.sym, sections);
    var base: src_files.InlineBase = .{};
    var pending: Pending = .{};
    var it = codeview.RecIter.initEx(unit.sym.data, .symbol, unit.sym.sym_align);
    while (it.next()) |record| {
        base.update(record, sections, &sep_map);
        switch (@as(codeview.SymKind, @fromBackingInt(record.header.kind))) {
            .inlinesite, .inlinesite2 => {},
            else => continue,
        }
        // the table is reserved even for a record cut short
        const line_table = try line_tables.push(arena, 256);
        if (first == null) first = line_table;
        const site = src_files.InlineSiteRecord.of(record) orelse continue;
        const accel = info.inlinees orelse continue;
        const inlinee = accel.find(site.inlinee) orelse continue;
        var decoder: Decoder = .init(inlinee.file_off, inlinee.first_source_ln, base.base_voff);
        decoder.separated_code_voffs = base.separated_code_voffs;
        if (!decoderIsValid(decoder, site.annots)) continue;
        pending.clear();
        try decode(arena, line_tables, line_table, info, map, &decoder, site.annots, &pending);
    }
    return first;
}

fn decode(
    arena: Allocator,
    line_tables: *model.LineTableChunkList,
    line_table: *model.LineTable,
    info: *const c13_info.C13Info,
    map: *const src_files.Map,
    decoder: *Decoder,
    annots: []const u8,
    pending: *Pending,
) Allocator.Error!void {
    var last_file_off: u32 = max_u32;
    var curr_file_off: u32 = max_u32;
    while (true) {
        const step = decoder.step(annots);
        if (step.flags & Flags.@"error" != 0) break;
        // a range can end after its last line; update the pending sequence
        // before a file change flushes it
        if (step.flags & (Flags.emit_range | Flags.extend_last_range) != 0 and pending.voffs.items.len != 0) {
            pending.voffs.items[pending.voffs.items.len - 1] = step.range.max;
        }
        if (step.flags & Flags.emit_file != 0) {
            last_file_off = curr_file_off;
            curr_file_off = step.file_off;
        }
        const line_count = pending.line_nums.items.len;
        if (step.flags == 0 and line_count > 0) {
            last_file_off = curr_file_off;
            curr_file_off = max_u32;
        }
        if (last_file_off != max_u32 and line_count != 0 and (step.flags & Flags.emit_file != 0 or step.flags == 0)) {
            if (c13.fileInfoFromChecksum(info.checksums, info.strings, last_file_off)) |file| {
                if (try src_files.lookup(arena, map, file.name)) |src_file| {
                    const voffs = try arena.dupe(u64, pending.voffs.items);
                    const line_nums = try arena.dupe(u32, pending.line_nums.items);
                    _ = building.lineTablePushSequence(arena, line_tables, line_table, src_file, voffs, line_nums, null) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        // `Pending` keeps one more address than lines
                        error.SequenceSizesDiffer => unreachable,
                    };
                }
            }
            pending.clear();
        }
        if (step.flags & Flags.emit_line != 0) {
            try pending.pushLine(arena, step.line_voff, step.line_voff_end, @truncate(step.ln));
        }
        if (step.flags == 0) break;
    }
}
