//! Locals and parameters: a REGREL32 at a register plus an offset, a
//! LOCAL whose locations the DEFRANGE records after it give. Ported from
//! the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c`
//! (`cv2r_convert`, the REGREL32 and LOCAL cases of symbols pass 2) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const helpers = @import("../helpers.zig");
const canonical = @import("../canonical.zig");
const location = @import("../location.zig");
const defranges = @import("defranges.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;
const X64Reg = codeview.X64Reg;

/// A local of `scope`, pushed into its locals.
pub fn pushLocal(w: *Walker, scope: *model.Scope, name: []const u8, ty: ?*model.Type, is_param: bool) Allocator.Error!*model.Symbol {
    const local = try scope.locals.push(w.arena, 8);
    local.container_scope = scope;
    local.is_param = is_param;
    local.name = name;
    local.type = ty;
    return local;
}

/// REGREL32: a local at a register plus an offset; a parameter while the
/// procedure's type has parameters left. Not made for optimized code,
/// whose LOCAL records say better.
pub fn regrel32(w: *Walker, record: Record) Allocator.Error!void {
    const regrel = helpers.recHeader(codeview.sym.Regrel32, record);
    try atRegister(w, regrel, codeview.nameFromSymbol(.regrel32, record.data));
}

/// BPREL32: the same from `ebp`, as Microsoft's compiler writes x86's; the
/// reference passes it over.
pub fn bprel32(w: *Walker, record: Record) Allocator.Error!void {
    const bprel = helpers.recHeader(codeview.sym.BPRel32, record);
    const at_ebp: ?codeview.sym.Regrel32 = if (bprel) |b| .{ .reg_off = b.off, .itype = b.itype, .reg = @backingInt(X64Reg.ebp) } else null;
    try atRegister(w, at_ebp, codeview.nameFromSymbol(.bprel32, record.data));
}

fn atRegister(w: *Walker, record: ?codeview.sym.Regrel32, name: []const u8) Allocator.Error!void {
    const c = w.c;
    if (!c.has(.locals) or !c.has(.scopes) or w.proc_flags & codeview.sym.ProcFlags.opt_dbg_info != 0) {
        w.regrel_idx += 1;
        return;
    }
    // a local outside any scope is malformed, and not counted
    const scope = w.openScope() orelse return;
    defer w.regrel_idx += 1;
    const regrel = record orelse return;
    var ty = c.typeFromItype(regrel.itype);
    const var_off = regrel.reg_off;

    var is_param = false;
    if (w.curr_proc_symbol) |proc| {
        if (proc.type) |pt| is_param = w.regrel_idx < pt.count;
    }
    var extra_indirection = false;
    if (ty) |t| {
        if (c.arch == .x64) extra_indirection = is_param and (t.byte_size > 8 or !isPow2OrZero(t.byte_size));
    }

    // a return value too large for a register has no type: it is the
    // procedure's return type, outside the frame
    const is_stack_reg = switch (c.arch) {
        .x64 => regrel.reg == @backingInt(X64Reg.rsp) or regrel.reg == @backingInt(X64Reg.rbp),
        .x86 => regrel.reg == @backingInt(X64Reg.esp) or regrel.reg == @backingInt(X64Reg.ebp),
        else => false,
    };
    if (is_stack_reg) {
        if (w.frameprocs.of(w.procedure_num)) |frameproc| {
            if (var_off > frameproc.frame_size and regrel.itype == 0) {
                if (scope.symbol) |sym| if (sym.type) |st| {
                    ty = st.direct_type;
                    extra_indirection = true;
                };
            }
        }
    }

    const local = try pushLocal(w, scope, name, ty, is_param);
    if (c.arch == .x86 and regrel.reg == @backingInt(codeview.kinds.AllReg.vframe)) {
        const loc = try defranges.atVirtualFrame(w, @bitCast(var_off), w.procedure_base_voff) orelse return;
        return location.pushEverywhere(w.arena, &local.location_cases, loc);
    }
    // the reference reads the whole register; its size and position are
    // not taken from the CodeView register
    const reg_code = canonical.regCodeFromCvReg(c.arch, regrel.reg);
    const loc = try location.fromAddrRegOff(w.arena, c.arch, reg_code, @intCast(c.arch.addrSize()), 0, @as(i32, @bitCast(var_off)), extra_indirection);
    try location.pushEverywhere(w.arena, &local.location_cases, loc);
}

fn isPow2OrZero(x: u32) bool {
    return x & (x -% 1) == 0;
}

/// LOCAL: a local whose locations follow as DEFRANGE records. A global or
/// static one would modify a global, which neither the reference nor this
/// makes.
pub fn localRecord(w: *Walker, record: Record) Allocator.Error!void {
    const c = w.c;
    if (!c.has(.locals) or !c.has(.scopes)) return;
    const scope = w.openScope() orelse return;
    const slocal = helpers.recHeader(codeview.sym.Local, record) orelse return;
    const flags = codeview.sym.LocalFlags;
    if (slocal.flags & (flags.global | flags.static) != 0) {
        w.defrange_target = null;
        return;
    }
    const name = codeview.nameFromSymbol(.local, record.data);
    w.defrange_target = try pushLocal(w, scope, name, c.typeFromItype(slocal.itype), slocal.flags & flags.param != 0);
}
