//! Where a local is: at a register plus an offset, directly or through a
//! bytecode stream where the offset is too large, and over an address
//! range less its gaps. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` ("Location Info Building
//! Helpers") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const pdb = @import("../../../pdb/__root__.zig");
const format = @import("../../format.zig");
const eval = @import("../../eval.zig");
const regs = @import("../../regs.zig");
const model = @import("../../make/model.zig");
const building = @import("../../make/building.zig");
const bytecode = @import("../../make/bytecode.zig");

const Allocator = std.mem.Allocator;
const EncodedFramePtrReg = codeview.sym.EncodedFramePtrReg;

/// `cv2r_reg_code_from_arch_encoded_fp_reg`: the register an encoded
/// frame pointer names, 0 for none or another architecture; x86's stack
/// pointer is the virtual frame (`fromVirtualFrame`), no register.
pub fn regCodeFromEncodedFpReg(arch: format.Arch, encoded: EncodedFramePtrReg) u8 {
    if (arch != .x64 and arch != .x86) return 0;
    const code: regs.RegCodeX64 = switch (encoded) {
        .stack_ptr => if (arch == .x64) .rsp else .nil,
        .frame_ptr => .rbp,
        .base_ptr => if (arch == .x64) .r13 else .rbx,
        else => .nil,
    };
    return @backingInt(code);
}

/// `cv2r_location_from_addr_reg_off`: the address at register `reg_code`
/// plus `offset`, read once more where `extra_indirection`. An offset
/// outside 16 bits is computed by bytecode.
pub fn fromAddrRegOff(arena: Allocator, arch: format.Arch, reg_code: u8, reg_byte_size: u8, reg_byte_pos: u8, offset: i64, extra_indirection: bool) Allocator.Error!model.Location {
    if (std.math.minInt(i16) <= offset and offset <= std.math.maxInt(i16)) {
        return .{
            .kind = if (extra_indirection) .addr_addr_reg_plus_off else .addr_reg_plus_off,
            .reg_code = reg_code,
            .offset = @bitCast(offset),
        };
    }
    var code: model.EvalBytecode = .{};
    _ = try bytecode.pushOp(arena, &code, .reg_read, eval.encodeRegReadParam(reg_code, reg_byte_size, reg_byte_pos));
    try bytecode.pushSconst(arena, &code, offset);
    _ = try bytecode.pushOp(arena, &code, .add, 0);
    if (extra_indirection) _ = try bytecode.pushOp(arena, &code, .mem_read, arch.addrSize());
    return .{ .kind = .addr_bytecode_stream, .bytecode = code };
}

/// The address at x86's virtual frame plus `offset`: the frame's canonical
/// address, aligned down where the function aligns its stack.
pub fn fromVirtualFrame(arena: Allocator, frame: pdb.frame_data.VirtualFrame, offset: i64) Allocator.Error!model.Location {
    // on unsigned numbers of 8 bytes
    const group = @as(u64, @backingInt(eval.EvalTypeGroup.u)) | 8 << 8;
    var code: model.EvalBytecode = .{};
    _ = try bytecode.pushOp(arena, &code, .push_cfa, 0);
    const last = frame.after + offset;
    if (frame.alignment == 1) {
        try bytecode.pushSconst(arena, &code, frame.offset + last);
    } else {
        try bytecode.pushSconst(arena, &code, frame.offset);
        _ = try bytecode.pushOp(arena, &code, .add, group);
        try bytecode.pushSconst(arena, &code, -@as(i64, frame.alignment));
        _ = try bytecode.pushOp(arena, &code, .bit_and, group);
        try bytecode.pushSconst(arena, &code, last);
    }
    _ = try bytecode.pushOp(arena, &code, .add, group);
    return .{ .kind = .addr_bytecode_stream, .bytecode = code };
}

/// The address read from register `reg_code` plus `offset`, plus `after`.
pub fn fromAddrAtRegOff(arena: Allocator, arch: format.Arch, reg_code: u8, offset: i64, after: i64) Allocator.Error!model.Location {
    const size: u8 = @intCast(arch.addrSize());
    if (after == 0) return fromAddrRegOff(arena, arch, reg_code, size, 0, offset, true);
    var code: model.EvalBytecode = .{};
    _ = try bytecode.pushOp(arena, &code, .reg_read, eval.encodeRegReadParam(reg_code, size, 0));
    for ([_]i64{ offset, after }, 0..) |o, i| {
        if (i == 1) _ = try bytecode.pushOp(arena, &code, .mem_read, size);
        try bytecode.pushSconst(arena, &code, o);
        _ = try bytecode.pushOp(arena, &code, .add, 0);
    }
    return .{ .kind = .addr_bytecode_stream, .bytecode = code };
}

/// Adds to `code` what computes the address `loc`, which `fromAddrRegOff`
/// or one of the others here made.
pub fn pushAddress(arena: Allocator, code: *model.EvalBytecode, arch: format.Arch, loc: model.Location) Allocator.Error!void {
    switch (loc.kind) {
        .addr_reg_plus_off, .addr_addr_reg_plus_off => {
            const size: u8 = @intCast(arch.addrSize());
            _ = try bytecode.pushOp(arena, code, .reg_read, eval.encodeRegReadParam(loc.reg_code, size, 0));
            try bytecode.pushSconst(arena, code, @bitCast(loc.offset));
            _ = try bytecode.pushOp(arena, code, .add, 0);
            if (loc.kind == .addr_addr_reg_plus_off) _ = try bytecode.pushOp(arena, code, .mem_read, size);
        },
        else => {
            var ops = loc.bytecode;
            bytecode.concatInPlace(code, &ops);
        },
    }
}

/// `cv2r_location_case_list_push_over_lvar_addr_range`: `loc` over
/// `voff_range` but for its gaps, which are the `LvarAddrGap`s that fill
/// `gaps`.
pub fn pushOverRange(arena: Allocator, cases: *model.LocationCaseList, loc: model.Location, voff_range: model.Rng1U64, gaps: []const u8) Allocator.Error!void {
    for (try rangesLessGaps(arena, voff_range, gaps)) |r| try building.locationCaseListPush(arena, cases, loc, r);
}

/// `voff_range` less the `LvarAddrGap`s that fill `gaps`.
pub fn rangesLessGaps(arena: Allocator, voff_range: model.Rng1U64, gaps: []const u8) Allocator.Error![]const model.Rng1U64 {
    var out: std.ArrayList(model.Rng1U64) = .empty;
    var cursor = voff_range.min;
    const gap_size = @sizeOf(codeview.sym.LvarAddrGap);
    var i: usize = 0;
    while (i + gap_size <= gaps.len) : (i += gap_size) {
        const off = std.mem.readInt(u16, gaps[i..][0..2], .little);
        const len = std.mem.readInt(u16, gaps[i + 2 ..][0..2], .little);
        const gap_first = voff_range.min +% off;
        const gap_opl = gap_first +% len;
        if (cursor < gap_first) try out.append(arena, .{ .min = cursor, .max = gap_first });
        cursor = gap_opl;
    }
    if (cursor < voff_range.max) try out.append(arena, .{ .min = cursor, .max = voff_range.max });
    return out.items;
}

/// `loc` at every address.
pub fn pushEverywhere(arena: Allocator, cases: *model.LocationCaseList, loc: model.Location) Allocator.Error!void {
    try building.locationCaseListPush(arena, cases, loc, .{ .min = 0, .max = std.math.maxInt(u64) });
}
