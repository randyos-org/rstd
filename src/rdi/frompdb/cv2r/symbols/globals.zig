//! Global and thread variables: each at its offset in the module or in
//! the thread's storage, with its type and container. Ported from the RAD
//! Debugger's `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the
//! LDATA32/GDATA32 and LTHREAD32/GTHREAD32 cases of symbols pass 2) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const helpers = @import("../helpers.zig");
const location = @import("../location.zig");
const containers = @import("containers.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;

fn fill(symbol: *model.Symbol, ty: ?*model.Type, is_extern: bool, container: containers.Container) void {
    symbol.is_extern = is_extern;
    symbol.name = container.name;
    symbol.type = ty;
    symbol.container_scope = container.scope;
    symbol.container_type = container.type;
    symbol.container_namespace = container.namespace;
}

/// LDATA32 and GDATA32; only a local one is in a scope. The reference
/// means to drop the duplicates a PDB spreads over its streams but does
/// not yet; nor does this.
pub fn data32(w: *Walker, record: Record) Allocator.Error!void {
    const c = w.c;
    const data = helpers.recHeader(codeview.sym.Data32, record) orelse return;
    const kind = helpers.symKind(record);
    const name = codeview.nameFromSymbol(kind, record.data);
    const voff = helpers.voffFromSoff(w.sections(), data.sec, data.off);
    const scope = if (kind == .ldata32) w.openScope() else null;
    const container = try containers.resolve(c, w.arena, name, scope);
    const symbol = try w.unit.global_variables.push(w.arena, w.caps.global_variables);
    fill(symbol, c.typeFromItype(data.itype), kind == .gdata32, container);
    try location.pushEverywhere(w.arena, &symbol.location_cases, .{ .kind = .module_off, .offset = voff });
}

/// LTHREAD32 and GTHREAD32.
pub fn thread32(w: *Walker, record: Record) Allocator.Error!void {
    const c = w.c;
    const thread = helpers.recHeader(codeview.sym.Thread32, record) orelse return;
    const kind = helpers.symKind(record);
    const name = codeview.nameFromSymbol(kind, record.data);
    const container = try containers.resolve(c, w.arena, name, w.openScope());
    const symbol = try w.unit.thread_variables.push(w.arena, w.caps.thread_variables);
    fill(symbol, c.typeFromItype(thread.itype), kind == .gthread32, container);
    try location.pushEverywhere(w.arena, &symbol.location_cases, .{ .kind = .tls_off, .offset = thread.tls_off });
}
