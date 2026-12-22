//! Global variables: each at its offset in the module, with its type and
//! container. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the
//! LDATA32/GDATA32 case of symbols pass 2) at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const building = @import("../../../make/building.zig");
const helpers = @import("../helpers.zig");
const containers = @import("containers.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;

/// The location of a symbol at a module offset, valid at every address.
pub fn moduleOffCase(arena: Allocator, symbol: *model.Symbol, voff: u64) Allocator.Error!void {
    try building.locationCaseListPush(arena, &symbol.location_cases, .{ .kind = .module_off, .offset = voff }, .{ .min = 0, .max = std.math.maxInt(u64) });
}

/// LDATA32 and GDATA32. The reference means to drop the duplicates a PDB
/// spreads over its streams but does not yet; nor does this.
pub fn data32(w: *Walker, record: Record) Allocator.Error!void {
    const c = w.c;
    const data = helpers.recHeader(codeview.sym.Data32, record) orelse return;
    const kind = helpers.symKind(record);
    const name = codeview.nameFromSymbol(kind, record.data);
    const voff = helpers.voffFromSoff(w.sections(), data.sec, data.off);
    const ty = c.typeFromItype(data.itype);

    const container_name: helpers.ContainerName = .of(name);
    var got_container = false;
    var container_type: ?*model.Type = null;
    if (container_name.name.len != 0) {
        container_type = try containers.typeFromName(c, w.arena, container_name.name);
        got_container = container_type != null;
    }
    var container_scope: ?*model.Scope = null;
    if (!got_container and kind == .ldata32) {
        if (w.top()) |t| {
            container_scope = t.*;
            got_container = container_scope != null;
        }
    }

    const symbol = try w.unit.global_variables.push(w.arena, w.caps.global_variables);
    symbol.is_extern = kind == .gdata32;
    symbol.name = if (got_container) name[container_name.opl..] else name;
    symbol.type = ty;
    symbol.container_scope = container_scope;
    symbol.container_type = container_type;
    try moduleOffCase(w.arena, symbol, voff);
}
