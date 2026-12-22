//! Procedures and thunks: each with its root scope, its address ranges
//! (separated chunks included), its container and its link name. Ported
//! from the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_convert`, the LPROC32/GPROC32 and THUNK32 cases of symbols pass
//! 2) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const helpers = @import("../helpers.zig");
const containers = @import("containers.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;
const max_u64 = std.math.maxInt(u64);

/// LPROC32 and GPROC32.
pub fn proc32(w: *Walker, record: Record) Allocator.Error!void {
    const c = w.c;
    const proc = helpers.recHeader(codeview.sym.Proc32, record) orelse return;
    const kind = helpers.symKind(record);
    const name = codeview.nameFromSymbol(kind, record.data);
    const ty = c.typeFromItype(proc.itype);
    w.procedure_base_voff = helpers.voffFromSoff(w.sections(), proc.sec, proc.off);
    const chunks = w.sep_map.fromParent(proc.sec, proc.off);
    w.separated_code_voffs = if (chunks) |ch| ch.voffs else &.{};

    // the container: a type of the name's prefix, else the open scope
    const container_name: helpers.ContainerName = .of(name);
    var got_container = false;
    var container_type: ?*model.Type = null;
    if (container_name.name.len != 0) {
        container_type = try containers.typeFromName(c, w.arena, container_name.name);
        got_container = container_type != null;
    }
    var container_scope: ?*model.Scope = null;
    if (!got_container) {
        if (w.top()) |t| if (t.*) |s| {
            container_scope = s;
            got_container = true;
        };
    }

    // a procedure's root scope covers its code and has no parent: scopes
    // are ranges of code, not namespaces
    var root_scope: ?*model.Scope = null;
    if (c.make_procedures or c.has(.scopes)) {
        const scope = try w.pushScope();
        root_scope = scope;
        const voff_first = w.procedure_base_voff;
        if (voff_first != 0) try w.pushScopeRange(scope, voff_first, voff_first +% proc.len);
        if (chunks) |ch| {
            for (ch.chunks.items) |chunk| {
                if (chunk.voff != max_u64 and chunk.sym.len != 0) try w.pushScopeRange(scope, chunk.voff, chunk.voff + chunk.sym.len);
            }
        }
    }

    // the entry's link name (a separated chunk may come first in address
    // order, so the entry is the procedure's own address)
    var link_name: []const u8 = "";
    if (root_scope != null and w.procedure_base_voff != 0) link_name = c.link_names.take(w.procedure_base_voff);

    const leaf_name = if (got_container) name[container_name.opl..] else name;
    if (c.make_procedures) {
        const symbol = try w.unit.procedures.push(w.arena, w.caps.procedures);
        symbol.is_extern = kind == .gproc32;
        symbol.name = leaf_name;
        symbol.link_name = if (c.p.single_symbol_name and leaf_name.len != 0) "" else link_name;
        symbol.type = ty;
        symbol.container_scope = container_scope;
        symbol.container_type = container_type;
        symbol.root_scope = root_scope;
        if (root_scope) |rs| rs.symbol = symbol;
        w.curr_proc_symbol = symbol;
    }
    if (root_scope) |rs| try w.push(rs);

    w.next_procedure_num += 1;
    w.procedure_num = w.next_procedure_num;
    if (chunks) |ch| {
        ch.root_scope = root_scope;
        ch.procedure_num = w.procedure_num;
        ch.proc_flags = proc.flags;
    }
    w.regrel_idx = 0;
    w.proc_flags = proc.flags;
}

/// THUNK32: a procedure of its own, with a root scope where it has code.
pub fn thunk32(w: *Walker, record: Record) Allocator.Error!void {
    const thunk = helpers.recHeader(codeview.sym.Thunk32, record) orelse return;
    const voff_first = helpers.voffFromSoff(w.sections(), thunk.sec, thunk.off);
    const voff_opl = voff_first +% thunk.len;
    const symbol = try w.unit.procedures.push(w.arena, w.caps.procedures);
    symbol.name = codeview.nameFromSymbol(.thunk32, record.data);
    symbol.is_thunk = true;
    if (voff_first != voff_opl) {
        const scope = try w.pushScope();
        try w.pushScopeRange(scope, voff_first, voff_opl);
        scope.symbol = symbol;
        symbol.root_scope = scope;
    }
}
