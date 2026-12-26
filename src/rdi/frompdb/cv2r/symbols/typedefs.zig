//! Typedefs: aliases of their types, taken only from the first unit and
//! outside any scope. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the UDT case
//! of symbols pass 2) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const helpers = @import("../helpers.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;

/// UDT, where types, UDTs or the type name map are a subset.
pub fn typedef(w: *Walker, record: Record) Allocator.Error!void {
    const c = w.c;
    if (w.unit_idx != 0 or w.top() != null) return;
    if (!c.hasAny(&.{ .types, .udts, .type_name_map })) return;
    const udt = helpers.recHeader(codeview.sym.UDT, record) orelse return;
    const ty = try c.unit_typedefs[w.unit_idx].push(w.arena, 4096);
    ty.kind = .alias;
    ty.name = codeview.nameFromSymbol(.udt, record.data);
    ty.direct_type = c.typeFromItype(udt.itype);
    if (ty.direct_type) |d| ty.byte_size = d.byte_size;
}
