//! The separated code of a module's procedures (MSVC's PGO splits a
//! procedure into chunks, each a SEPCODE record naming its parent): each
//! parent's chunks and their addresses. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_separated_code_map_from_sym`, `cv2r_separated_code_from_parent`)
//! and `rdi_from_codeview.h` (`CV2R_SeparatedCode*`) at d33d0a49 (MIT; Epic
//! Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const model = @import("../../make/model.zig");
const params = @import("params.zig");
const helpers = @import("helpers.zig");

const Allocator = std.mem.Allocator;
const max_u64 = std.math.maxInt(u64);

/// `CV2R_SeparatedCodeChunk`; `voff` is all ones for a chunk whose
/// address is out of its section.
pub const Chunk = struct {
    sym: codeview.sym.Sepcode,
    voff: u64,
};

/// `CV2R_SeparatedCode`: a parent's chunks, in record order, and what the
/// symbols pass learns of the parent.
pub const SeparatedCode = struct {
    chunks: std.ArrayList(Chunk) = .empty,
    /// Each chunk's `voff`, for the inline site decoder.
    voffs: []u64 = &.{},
    root_scope: ?*model.Scope = null,
    procedure_num: u64 = 0,
    proc_flags: u8 = 0,
};

/// `CV2R_SeparatedCodeMap`, keyed by the parent's section and offset.
pub const Map = struct {
    map: std.AutoHashMapUnmanaged(u64, *SeparatedCode) = .empty,

    fn key(sec: u16, off: u32) u64 {
        return (@as(u64, sec) << 32) | off;
    }

    /// `cv2r_separated_code_from_parent`.
    pub fn fromParent(m: *const Map, sec: u16, off: u32) ?*SeparatedCode {
        return m.map.get(key(sec, off));
    }

    /// `cv2r_separated_code_map_from_sym`: every SEPCODE record of `sym`,
    /// which may follow its parent's END, matched by section and offset.
    /// A chunk out of its section keeps a place, its `voff` all ones, so
    /// that the chunks keep their numbers.
    pub fn init(arena: Allocator, sym: codeview.SymbolStream, sections: []const params.Section) Allocator.Error!Map {
        var m: Map = .{};
        var it = codeview.RecIter.initEx(sym.data, .symbol, sym.sym_align);
        while (it.next()) |record| {
            if (helpers.symKind(record) != .sepcode) continue;
            const sep = helpers.recHeader(codeview.sym.Sepcode, record) orelse continue;
            const gop = try m.map.getOrPut(arena, key(sep.sec_parent, sep.sec_parent_off));
            if (!gop.found_existing) {
                gop.value_ptr.* = try arena.create(SeparatedCode);
                gop.value_ptr.*.* = .{};
            }
            try gop.value_ptr.*.chunks.append(arena, .{ .sym = sep, .voff = chunkVoff(sections, sep) });
        }
        var vit = m.map.valueIterator();
        while (vit.next()) |parent| {
            const p = parent.*;
            p.voffs = try arena.alloc(u64, p.chunks.items.len);
            for (p.voffs, p.chunks.items) |*v, c| v.* = c.voff;
        }
        return m;
    }
};

fn chunkVoff(sections: []const params.Section, sep: codeview.sym.Sepcode) u64 {
    if (sep.sec == 0 or sep.sec > sections.len) return max_u64;
    const section = sections[sep.sec - 1];
    const sec_off: u64 = sep.sec_off;
    const len: u64 = sep.len;
    if (sec_off < section.vsize and len <= section.vsize - sec_off and
        section.voff < max_u64 - sec_off and
        len <= max_u64 - section.voff - sec_off)
    {
        return helpers.voffFromSoff(sections, sep.sec, sep.sec_off);
    }
    return max_u64;
}
