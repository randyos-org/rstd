//! The link names of the global symbol stream's PUB32 records by address,
//! and how many symbols took each. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "build link
//! name map") and `rdi_from_codeview.h` (`CV2R_LinkNameMap`) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const params = @import("params.zig");
const helpers = @import("helpers.zig");

const Allocator = std.mem.Allocator;

/// `CV2R_LinkNameNode`.
pub const LinkName = struct {
    name: []const u8,
    /// Bumped atomically by the symbols pass of every unit, once for each
    /// procedure that takes it; procedures are fewer than the bytes of
    /// their records, so a `usize` holds it.
    referencing_symbol_count: usize = 0,
};

/// `CV2R_LinkNameMap`. The reference pushes each record at the front of
/// its bucket and finds the first with the address, so the last record at
/// an address wins; so it does here.
pub const Map = struct {
    map: std.AutoHashMapUnmanaged(u64, LinkName) = .empty,

    /// The link name at `voff`, null for none.
    pub fn find(m: *const Map, voff: u64) ?*LinkName {
        return m.map.getPtr(voff);
    }

    /// The link name at `voff`, counting the symbol that takes it; empty
    /// for none.
    pub fn take(m: *const Map, voff: u64) []const u8 {
        const n = m.find(voff) orelse return "";
        _ = @atomicRmw(usize, &n.referencing_symbol_count, .Add, 1, .monotonic);
        return n.name;
    }

    /// Whether a symbol took the link name at `voff`.
    pub fn taken(m: *const Map, voff: u64) bool {
        const n = m.find(voff) orelse return false;
        return @atomicLoad(usize, &n.referencing_symbol_count, .monotonic) != 0;
    }
};

/// The map from the PUB32 records of `global`, the global symbol stream,
/// when procedures are made; empty otherwise.
pub fn build(arena: Allocator, global: codeview.SymbolStream, sections: []const params.Section, make_procedures: bool) Allocator.Error!Map {
    var m: Map = .{};
    if (!make_procedures) return m;
    var it = codeview.RecIter.initEx(global.data, .symbol, global.sym_align);
    while (it.next()) |record| {
        if (helpers.symKind(record) != .pub32) continue;
        const pub32 = helpers.recHeader(codeview.sym.Pub32, record) orelse continue;
        const name = codeview.nameFromSymbol(.pub32, record.data);
        const voff = helpers.voffFromSoff(sections, pub32.sec, pub32.off);
        try m.map.put(arena, voff, .{ .name = name });
    }
    return m;
}
