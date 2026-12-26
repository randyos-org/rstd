//! The source files: every file a unit's lines or inline sites name,
//! gathered per unit, then made one source file per sanitized path in
//! unit order. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "gather all
//! file paths" and "build unified collection & map for source files") and
//! `rdi_from_codeview.h` (`CV2R_SrcFileStub`, `CV2R_SrcFileMap`) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const model = @import("../../make/model.zig");
const params = @import("params.zig");
const helpers = @import("helpers.zig");
const paths = @import("paths.zig");
const canonical = @import("canonical.zig");
const sepcode = @import("sepcode.zig");
const c13_info = @import("c13_info.zig");

const Allocator = std.mem.Allocator;
const c13 = codeview.c13;
const Flags = codeview.inline_site.StepFlags;
const max_u32 = std.math.maxInt(u32);

/// `CV2R_SrcFileStub`: a file a unit names, its path sanitized.
pub const Stub = struct {
    file_path: []const u8,
    checksum_kind: c13.ChecksumKind,
    checksum: []const u8,
};

/// A unit's stubs, each path once, in the order first named. The
/// reference dedups across the units of a lane; per unit, the files keep
/// the same order once joined.
const StubSet = struct {
    seen: std.StringHashMapUnmanaged(void) = .empty,
    stubs: std.ArrayList(Stub) = .empty,

    fn add(s: *StubSet, arena: Allocator, raw_path: []const u8, kind: c13.ChecksumKind, checksum: []const u8) Allocator.Error!void {
        const path = try paths.sanitize(arena, raw_path);
        const gop = try s.seen.getOrPut(arena, path);
        if (gop.found_existing) return;
        try s.stubs.append(arena, .{ .file_path = path, .checksum_kind = kind, .checksum = checksum });
    }
};

/// Where an inline site's code is based: the procedure it is in, and that
/// procedure's separated chunks. Tracked over a unit's records by
/// LPROC32, GPROC32 and SEPCODE.
pub const InlineBase = struct {
    base_voff: u64 = 0,
    separated_code_voffs: []const u64 = &.{},

    /// Updates the base from a procedure or SEPCODE record; others are
    /// left alone.
    pub fn update(b: *InlineBase, record: codeview.Record, sections: []const params.Section, map: *const sepcode.Map) void {
        switch (helpers.symKind(record)) {
            .lproc32, .gproc32 => {
                const proc32 = helpers.recHeader(codeview.sym.Proc32, record) orelse return;
                b.set(sections, map, proc32.sec, proc32.off);
            },
            .sepcode => {
                const sep = helpers.recHeader(codeview.sym.Sepcode, record) orelse return;
                b.set(sections, map, sep.sec_parent, sep.sec_parent_off);
            },
            else => {},
        }
    }

    fn set(b: *InlineBase, sections: []const params.Section, map: *const sepcode.Map, sec: u16, off: u32) void {
        b.base_voff = helpers.voffFromSoff(sections, sec, off);
        b.separated_code_voffs = if (map.fromParent(sec, off)) |chunks| chunks.voffs else &.{};
    }
};

/// An INLINESITE or INLINESITE2 record's fixed part and binary
/// annotations, null for another kind or one too short.
pub const InlineSiteRecord = struct {
    inlinee: codeview.ItemId,
    annots: []const u8,

    pub fn of(record: codeview.Record) ?InlineSiteRecord {
        const header_size: usize = switch (helpers.symKind(record)) {
            .inlinesite => @sizeOf(codeview.sym.InlineSite),
            .inlinesite2 => @sizeOf(codeview.sym.InlineSite2),
            else => return null,
        };
        const site = helpers.recHeader(codeview.sym.InlineSite, record) orelse return null;
        if (record.data.len < header_size) return null;
        return .{ .inlinee = site.inlinee, .annots = record.data[header_size..] };
    }
};

/// The files unit `unit` names, its inline sites' first, then its line
/// blocks'.
pub fn gatherUnit(arena: Allocator, unit: *const params.CompUnit, info: *const c13_info.C13Info, sections: []const params.Section) Allocator.Error![]const Stub {
    var set: StubSet = .{};
    const map: sepcode.Map = try .init(arena, unit.sym, sections);
    var base: InlineBase = .{};
    var it = codeview.RecIter.initEx(unit.sym.data, .symbol, unit.sym.sym_align);
    while (it.next()) |record| {
        base.update(record, sections, &map);
        const site = InlineSiteRecord.of(record) orelse continue;
        const accel = info.inlinees orelse continue;
        const inlinee = accel.find(site.inlinee) orelse continue;
        try gatherInlineSite(arena, &set, info, inlinee, site.annots, base);
    }
    for (info.lines) |lines| try set.add(arena, lines.file_name, lines.checksum_kind, lines.checksum);
    return set.stubs.items;
}

fn gatherInlineSite(arena: Allocator, set: *StubSet, info: *const c13_info.C13Info, inlinee: *const c13.InlineeLinesParsed, annots: []const u8, base: InlineBase) Allocator.Error!void {
    var last_file_off: u32 = max_u32;
    var curr_file_off: u32 = max_u32;
    var line_count: u64 = 0;
    var decoder: codeview.InlineSiteDecoder = .init(inlinee.file_off, inlinee.first_source_ln, base.base_voff);
    decoder.separated_code_voffs = base.separated_code_voffs;
    while (true) {
        const step = decoder.step(annots);
        if (step.flags & Flags.@"error" != 0) break;
        if (step.flags & Flags.emit_file != 0) {
            last_file_off = curr_file_off;
            curr_file_off = step.file_off;
        }
        if (step.flags == 0 and line_count > 0) {
            last_file_off = curr_file_off;
            curr_file_off = max_u32;
        }
        if (last_file_off != max_u32 and line_count != 0 and (step.flags & Flags.emit_file != 0 or step.flags == 0)) {
            const file = c13.fileInfoFromChecksum(info.checksums, info.strings, last_file_off) orelse {
                line_count = 0;
                if (step.flags == 0) break;
                if (step.flags & Flags.emit_line != 0) line_count += 1;
                continue;
            };
            try set.add(arena, file.name, file.checksum_kind, file.checksum);
            line_count = 0;
        }
        if (step.flags & Flags.emit_line != 0) line_count += 1;
        if (step.flags == 0) break;
    }
}

/// `CV2R_SrcFileMap`: the source files by sanitized path.
pub const Map = std.StringHashMapUnmanaged(*model.SrcFile);

/// Every unit's stubs made source files, each path once, in unit order;
/// the source files go into `src_files`.
pub fn buildMap(arena: Allocator, src_files: *model.SrcFileChunkList, unit_stubs: []const []const Stub) Allocator.Error!Map {
    var total: u64 = 0;
    for (unit_stubs) |stubs| total += stubs.len;
    var map: Map = .empty;
    try map.ensureTotalCapacity(arena, @intCast(total));
    for (unit_stubs) |stubs| {
        for (stubs) |stub| {
            const gop = map.getOrPutAssumeCapacity(stub.file_path);
            if (gop.found_existing) continue;
            const f = try src_files.push(arena, total);
            f.path = try arena.dupe(u8, stub.file_path);
            f.checksum_kind = canonical.checksumKindFromCv(stub.checksum_kind);
            f.checksum = try arena.dupe(u8, stub.checksum);
            gop.key_ptr.* = f.path;
            gop.value_ptr.* = f;
        }
    }
    return map;
}

/// The source file of a file name as a line block or an inline site
/// names it, null for none.
pub fn lookup(arena: Allocator, map: *const Map, raw_path: []const u8) Allocator.Error!?*model.SrcFile {
    const path = try paths.sanitize(arena, raw_path);
    defer arena.free(path);
    return map.get(path);
}
