//! Constants: their value as eight bytes, their name qualified by their
//! type's container. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the CONSTANT
//! case of symbols pass 2) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const helpers = @import("../helpers.zig");
const location = @import("../location.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;

/// CONSTANT, where constants are a subset.
pub fn constant(w: *Walker, record: Record) Allocator.Error!void {
    const c = w.c;
    if (!c.has(.constants)) return;
    const sym = helpers.recHeader(codeview.sym.Constant, record) orelse return;
    const ty = c.typeFromItype(sym.itype);
    const val64 = codeview.readNumeric(record.data, @sizeOf(codeview.sym.Constant)).toU64();
    const name = codeview.nameFromSymbol(.constant, record.data);
    var qualified = name;
    if (ty) |t| {
        const opl = helpers.endOfCplusplusContainerName(t.name);
        if (opl != 0) qualified = try std.mem.concat(w.arena, u8, &.{ t.name[0..opl], name });
    }
    if (qualified.len == 0) return;
    const cnst = try w.unit.constants.push(w.arena, w.caps.constants);
    cnst.name = qualified;
    cnst.type = ty;
    var val_data: [8]u8 = undefined;
    std.mem.writeInt(u64, &val_data, val64, .little);
    try location.pushEverywhere(w.arena, &cnst.location_cases, .{ .kind = .constant_data_off, .value_data = try w.arena.dupe(u8, &val_data) });
}
