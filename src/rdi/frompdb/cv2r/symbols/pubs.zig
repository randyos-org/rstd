//! Procedures and variables made from the PUB32 records no other symbol
//! took the link name of, sized by the section contribution they are in.
//! Ported from the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_convert`, "produce requested procedure/data stubs from uncovered
//! pub32 symbols") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const pdb = @import("../../../../pdb/__root__.zig");
const model = @import("../../../make/model.zig");
const building = @import("../../../make/building.zig");
const helpers = @import("../helpers.zig");
const context = @import("../context.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;
const Flags = codeview.sym.Pub32Flags;

/// Pushes the stubs into `unit`, the global unit. The size comes from
/// `pdb.dbi.contributionFromVoff`, whose search, unlike the reference's,
/// also finds the contribution it narrows down to.
pub fn produceStubs(c: *const Context, arena: Allocator, unit: *model.Unit) Allocator.Error!void {
    const global = c.p.comp_units[0].sym;
    var it = codeview.RecIter.initEx(global.data, .symbol, global.sym_align);
    while (it.next()) |record| {
        if (helpers.symKind(record) != .pub32) continue;
        const pub32 = helpers.recHeader(codeview.sym.Pub32, record) orelse continue;
        const is_procedure = pub32.flags & (Flags.code | Flags.function) != 0;
        if (if (is_procedure) !c.make_procedures else !c.make_global_vars) continue;
        const name = codeview.nameFromSymbol(.pub32, record.data);
        const voff = helpers.voffFromSoff(c.sections(), pub32.sec, pub32.off);
        if (c.link_names.taken(voff)) continue;
        var voff_opl = voff +% 1;
        if (pdb.dbi.contributionFromVoff(c.p.comp_unit_contributions, voff)) |contrib| voff_opl = contrib.voff_opl;
        const symbols = if (is_procedure) &unit.procedures else &unit.global_variables;
        const symbol = try symbols.push(arena, 64);
        symbol.name = name;
        symbol.link_name = if (c.p.single_symbol_name and name.len != 0) "" else name;
        if (is_procedure) {
            const scope = try unit.scopes.push(arena, 64);
            scope.symbol = symbol;
            try building.scopePushVoffRange(arena, &unit.scopes, scope, .{ .min = voff, .max = voff_opl });
            symbol.root_scope = scope;
        }
    }
}
