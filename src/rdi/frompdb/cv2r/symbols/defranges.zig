//! Where the last LOCAL is over a range of addresses: in a register, at
//! the frame pointer or a register plus an offset. Ported from the RAD
//! Debugger's `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the
//! DEFRANGE_REGISTER, DEFRANGE_FRAMEPOINTER_REL,
//! DEFRANGE_SUBFIELD_REGISTER, DEFRANGE_FRAMEPOINTER_REL_FULL_SCOPE and
//! DEFRANGE_REGISTER_REL cases of symbols pass 2) at d33d0a49 (MIT; Epic
//! Games Tools); and LLVM 23's DEFRANGE_REGISTER_REL_INDIR.

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const helpers = @import("../helpers.zig");
const canonical = @import("../canonical.zig");
const location = @import("../location.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;
const sym = codeview.sym;

/// The gaps that fill a DEFRANGE record after its fixed part `T`, which
/// it must have.
fn gapsAfter(comptime T: type, record: Record) []const u8 {
    return record.data[@sizeOf(T)..];
}

fn voffRange(w: *const Walker, range: sym.LvarAddrRange) model.Rng1U64 {
    const first = helpers.voffFromSoff(w.sections(), range.sec, range.off);
    return .{ .min = first, .max = first +% range.len };
}

/// The target at `offset` from the current procedure's frame pointer, null
/// where there is no procedure or it has no frame info; `voff` is in it.
fn atFramePointer(w: *const Walker, target: *const model.Symbol, offset: i32, voff: u64) Allocator.Error!?model.Location {
    const frameproc = w.frameprocs.of(w.procedure_num) orelse return null;
    const encoded = codeview.info.pickFpEncoding(frameproc, target.is_param);
    if (w.c.arch == .x86 and encoded == .stack_ptr) return atVirtualFrame(w, offset, voff);
    const reg_code = location.regCodeFromEncodedFpReg(w.c.arch, encoded);
    return try location.fromAddrRegOff(w.arena, w.c.arch, reg_code, @intCast(w.c.arch.addrSize()), 0, offset, false);
}

/// `offset` from x86's virtual frame at `voff`, null without frame data.
pub fn atVirtualFrame(w: *const Walker, offset: i32, voff: u64) Allocator.Error!?model.Location {
    const frame = w.c.p.frames.virtualFrame(voff) orelse return null;
    return try location.fromVirtualFrame(w.arena, frame, offset);
}

/// A DEFRANGE record, for the last LOCAL; one without a LOCAL before it
/// is dropped.
pub fn defrange(w: *Walker, record: Record) Allocator.Error!void {
    const target = w.defrange_target orelse return;
    const arena = w.arena;
    const arch = w.c.arch;
    const cases = &target.location_cases;
    switch (helpers.symKind(record)) {
        .defrange_register => {
            const d = helpers.recHeader(sym.DefrangeRegister, record) orelse return;
            const gaps = gapsAfter(sym.DefrangeRegister, record);
            const loc: model.Location = .{ .kind = .val_reg, .reg_code = canonical.regCodeFromCvReg(arch, d.reg) };
            try location.pushOverRange(arena, cases, loc, voffRange(w, d.range), gaps);
        },
        .defrange_framepointer_rel => {
            const d = helpers.recHeader(sym.DefrangeFramepointerRel, record) orelse return;
            const gaps = gapsAfter(sym.DefrangeFramepointerRel, record);
            const range = voffRange(w, d.range);
            const loc = try atFramePointer(w, target, d.off, range.min) orelse return;
            try location.pushOverRange(arena, cases, loc, range, gaps);
        },
        .defrange_subfield_register => {
            const d = helpers.recHeader(sym.DefrangeSubfieldRegister, record) orelse return;
            const gaps = gapsAfter(sym.DefrangeSubfieldRegister, record);
            // a part of the local in a register is not supported
            if (d.field_offset != 0) return;
            const loc: model.Location = .{ .kind = .val_reg, .reg_code = canonical.regCodeFromCvReg(arch, d.reg) };
            try location.pushOverRange(arena, cases, loc, voffRange(w, d.range), gaps);
        },
        .defrange_framepointer_rel_full_scope => {
            const d = helpers.recHeader(sym.DefrangeFramepointerRelFullScope, record) orelse return;
            const loc = try atFramePointer(w, target, d.off, w.procedure_base_voff) orelse return;
            try location.pushEverywhere(arena, cases, loc);
        },
        .defrange_register_rel => {
            const d = helpers.recHeader(sym.DefrangeRegisterRel, record) orelse return;
            const gaps = gapsAfter(sym.DefrangeRegisterRel, record);
            const range = voffRange(w, d.range);
            if (arch == .x86 and d.reg == @backingInt(codeview.kinds.AllReg.vframe)) {
                const loc = try atVirtualFrame(w, d.reg_off, range.min) orelse return;
                return location.pushOverRange(arena, cases, loc, range, gaps);
            }
            // the reference reads the whole register here too
            const reg_code = canonical.regCodeFromCvReg(arch, d.reg);
            const loc = try location.fromAddrRegOff(arena, arch, reg_code, @intCast(arch.addrSize()), 0, d.reg_off, false);
            try location.pushOverRange(arena, cases, loc, range, gaps);
        },
        // not the reference's, which does not know the record
        .defrange_register_rel_indir => {
            const d = helpers.recHeader(sym.DefrangeRegisterRelIndir, record) orelse return;
            const gaps = gapsAfter(sym.DefrangeRegisterRelIndir, record);
            // a part of the local is not supported
            if (d.offsetParent() != 0) return;
            const loc = try location.fromAddrAtRegOff(arena, arch, canonical.regCodeFromCvReg(arch, d.reg), d.reg_off, d.udt_off);
            try location.pushOverRange(arena, cases, loc, voffRange(w, d.range), gaps);
        },
        else => {},
    }
}
