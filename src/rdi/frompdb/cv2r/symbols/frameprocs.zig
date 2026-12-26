//! Symbols pass 1: each procedure's frame info, by its number in the unit.
//! Ported from the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_convert`, "symbols pass 1: produce procedure frame info map") at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const helpers = @import("../helpers.zig");

const Allocator = std.mem.Allocator;
const Frameproc = codeview.sym.Frameproc;

/// Per procedure, counted from one in record order, the FRAMEPROC inside
/// it; the last such procedure is the last entry.
pub const Frameprocs = struct {
    list: []?Frameproc = &.{},

    /// The frame info of procedure `procedure_num`, null for none.
    pub fn of(f: Frameprocs, procedure_num: u64) ?Frameproc {
        if (procedure_num == 0 or procedure_num > f.list.len) return null;
        return f.list[@intCast(procedure_num - 1)];
    }
};

pub fn gather(arena: Allocator, sym: codeview.SymbolStream) Allocator.Error!Frameprocs {
    var procedures: u64 = 0;
    var it = codeview.RecIter.initEx(sym.data, .symbol, sym.sym_align);
    while (it.next()) |record| {
        if (isProc(record)) procedures += 1;
    }
    const list = try arena.alloc(?Frameproc, @intCast(procedures));
    @memset(list, null);
    var procedure_num: u64 = 0;
    var count: u64 = 0;
    it = codeview.RecIter.initEx(sym.data, .symbol, sym.sym_align);
    while (it.next()) |record| {
        if (isProc(record)) {
            procedure_num += 1;
            continue;
        }
        if (helpers.symKind(record) != .frameproc or procedure_num == 0) continue;
        const frameproc = helpers.recHeader(Frameproc, record) orelse continue;
        list[@intCast(procedure_num - 1)] = frameproc;
        count = @max(count, procedure_num);
    }
    return .{ .list = list[0..@intCast(count)] };
}

fn isProc(record: codeview.Record) bool {
    return switch (helpers.symKind(record)) {
        .lproc32, .gproc32 => helpers.recHeader(codeview.sym.Proc32, record) != null,
        else => false,
    };
}
