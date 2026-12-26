//! Constants: their value as eight bytes, their name qualified by their
//! type's container; one in a function is a local of its scope. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the CONSTANT
//! case of symbols pass 2) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const helpers = @import("../helpers.zig");
const location = @import("../location.zig");
const walker = @import("walker.zig");

const locals = @import("locals.zig");
const eval = @import("../../../eval.zig");
const model = @import("../../../make/model.zig");
const bytecode = @import("../../../make/bytecode.zig");
const layout = @import("../../../make/type_layout.zig");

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
    if (w.openScope()) |scope| {
        if (c.has(.locals) and c.has(.scopes)) return inScope(w, scope, name, ty, val64);
    }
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

/// A constant of a function: a local, where the reference makes one of the
/// program, which every function then sees. LLVM writes one for a variable
/// of optimized code that is a constant anywhere, or that has a constant
/// part, with the last such number, though the variable may have other
/// values elsewhere: a number is marked as a guess, and a record, which one
/// number cannot be, has no place.
pub fn inScope(w: *Walker, scope: *model.Scope, name: []const u8, ty: ?*model.Type, value: u64) Allocator.Error!void {
    const local = try locals.pushLocal(w, scope, name, ty, false);
    const t = ty orelse return;
    if (!layout.isScalar(t) or t.byte_size > 8) return;
    var code: model.EvalBytecode = .{};
    try bytecode.pushUconst(w.arena, &code, value);
    const microsoft = std.mem.startsWith(u8, w.c.p.comp_units[w.unit_idx].sym.info.compiler_name, "Microsoft");
    if (!microsoft and w.proc_flags & codeview.sym.ProcFlags.opt_dbg_info != 0) _ = try bytecode.pushOp(w.arena, &code, eval.guess, 0);
    try location.pushEverywhere(w.arena, &local.location_cases, .{ .kind = .val_bytecode_stream, .bytecode = code });
}
