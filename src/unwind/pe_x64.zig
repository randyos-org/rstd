//! The x64 unwinder of PE images: a frame's caller found by its
//! function's `.pdata` entry and unwind codes, by running the rest of an
//! epilog it is stopped in, or, for a leaf function with no entry, by the
//! return address at the stack pointer. A port of the RAD Debugger's
//! `pe_x64_uwnd_step` (`pe/x64/unwind/pe_x64_unwind.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. Where a read
//! fails, the step ends there, where the reference goes on through the
//! codes with that read's bytes zero and reports the last read it missed.

const std = @import("std");
const unwind = @import("__root__.zig");
const arch_mod = @import("../arch/__root__.zig");
const bytes = @import("../bytes.zig");
const format = @import("../pe/format.zig");
const pdata_mod = @import("../pe/pdata.zig");
const uc = @import("../pe/unwind_codes.zig");
const regs = @import("pe_x64_regs.zig");
const epilog = @import("pe_x64_epilog.zig");

const Arch = arch_mod.Arch;
const MemoryMap = unwind.MemoryMap;
const StepResult = unwind.StepResult;
const IntelPdata = format.IntelPdata;
const RegCode = arch_mod.x64.RegCode;

/// The `.pdata` entry of the function holding `voff`;
/// `pe_x64_uwnd_intel_pdata_from_voff`.
pub fn pdataFromVoff(pdata: []const u8, voff: u64) ?IntelPdata {
    const off = pdata_mod.offFromVoff(pdata, voff) orelse return null;
    return bytes.readAt(IntelPdata, pdata, off);
}

fn readStruct(comptime T: type, map: *const MemoryMap, vaddr: u64) ?T {
    var buf: [@sizeOf(T)]u8 = undefined;
    if (map.read(vaddr, &buf) != buf.len) return null;
    return bytes.readAt(T, &buf, 0);
}

/// One frame's step; see `unwind.step`. `module.pdata` null is no unwind
/// information, an error, as the reference's null `unwind_info`.
pub fn step(arch: Arch, map: *const MemoryMap, module: unwind.ModuleInfo, block: []u8, cfa: *u64) StepResult {
    const pdata = module.pdata orelse return .{};
    if (block.len < @sizeOf(arch_mod.x64.RegBlock)) return .{};

    // on PE/x64, the frame base address is always rsp
    cfa.* = regs.get(block, .rsp);
    const rip = regs.get(block, .rip);
    const rip_voff = rip -% module.base_vaddr;
    const first = pdataFromVoff(pdata, rip_voff);

    var in_epilog = false;
    var code_buf: [epilog.instruction_data_cap]u8 = undefined;
    var code: []const u8 = "";
    if (first) |p| {
        const n: usize = @intCast(map.read(rip, &code_buf));
        if (n == 0) return .missed(rip, epilog.instruction_data_cap);
        code = code_buf[0..n];
        in_epilog = epilog.isEpilog(code, rip, module.base_vaddr, p);
    }

    var did_machframe = false;
    if (first) |p| {
        if (in_epilog) {
            const r = epilog.unwindEpilog(code, map, block);
            if (r.status != .good) return r;
        } else {
            const r = unwindByCodes(map, module.base_vaddr, p, rip_voff, block, &did_machframe);
            if (r.status != .good) return r;
        }
    }

    // no `.pdata`, or codes that left the return address on the stack
    if (first == null or (!in_epilog and !did_machframe)) return unwind.stepModuleless(arch, map, block);
    return .{ .status = .good };
}

/// Undoes the prolog's operations that ran before `rip_voff`, for `first`
/// and the entries it is chained to; the xdata half of `pe_x64_uwnd_step`.
fn unwindByCodes(map: *const MemoryMap, base: u64, first: IntelPdata, rip_voff: u64, block: []u8, did_machframe: *bool) StepResult {
    // the frame register comes from the first entry's header
    const head_vaddr = base + first.voff_unwind_info;
    const head = readStruct(uc.UnwindInfo, map, head_vaddr) orelse return .missed(head_vaddr, @sizeOf(uc.UnwindInfo));
    const frame_reg: RegCode = if (head.frameReg() != 0) regs.gprCode(head.frameReg()) else .rsp;
    const frame_off: u64 = head.frameOff();

    var pdata = first;
    var last: ?IntelPdata = null;
    while (true) {
        if (last) |l| if (std.meta.eql(l, pdata)) break;
        const info_off: u64 = pdata.voff_unwind_info;
        const info_vaddr = base + info_off;
        const info = readStruct(uc.UnwindInfo, map, info_vaddr) orelse return .missed(info_vaddr, @sizeOf(uc.UnwindInfo));
        var codes_buf: [255 * @sizeOf(uc.UnwindCode)]u8 = undefined;
        const codes_bytes = codes_buf[0 .. @as(usize, info.codes_num) * @sizeOf(uc.UnwindCode)];
        const codes_vaddr = info_vaddr + @sizeOf(uc.UnwindInfo);
        if (map.read(codes_vaddr, codes_bytes) != codes_bytes.len) return .missed(codes_vaddr, codes_bytes.len);
        const frame_base = regs.get(block, frame_reg) -% frame_off * 16;

        const count: usize = info.codes_num;
        var i: usize = 0;
        while (i < count) {
            const c = codeAt(codes_bytes, i);
            const op = c.opCode();
            const op_info = c.opInfo();
            var slots: usize = uc.slotCount(op);
            if (op == uc.OpCode.alloc_large and op_info == 1) slots += 1;
            if (slots == 0 or i + slots > count) return .{};
            defer i += slots;
            // an operation is undone once rip is past it
            if (pdata.voff_first + @as(u64, c.off_in_prolog) > rip_voff) continue;
            const rsp = regs.get(block, .rsp);
            switch (op) {
                uc.OpCode.push_nonvol => {
                    const value = map.readInt(u64, rsp) orelse return .missed(rsp, 8);
                    regs.set(block, regs.gprCode(op_info), value);
                    regs.set(block, .rsp, rsp + 8);
                },
                uc.OpCode.alloc_large => {
                    const size: u64 = switch (op_info) {
                        0 => @as(u64, codeAt(codes_bytes, i + 1).int()) * 8,
                        1 => farOperand(codes_bytes, i),
                        else => return .{},
                    };
                    regs.set(block, .rsp, rsp +% size);
                },
                uc.OpCode.alloc_small => regs.set(block, .rsp, rsp +% (@as(u64, op_info) * 8 + 8)),
                // put the stack pointer back to the frame base
                uc.OpCode.set_fpreg => regs.set(block, .rsp, frame_base),
                uc.OpCode.save_nonvol, uc.OpCode.save_nonvol_far => {
                    const off = if (op == uc.OpCode.save_nonvol) @as(u64, codeAt(codes_bytes, i + 1).int()) * 8 else farOperand(codes_bytes, i);
                    const addr = frame_base +% off;
                    const value = map.readInt(u64, addr) orelse return .missed(addr, 8);
                    regs.set(block, regs.gprCode(op_info), value);
                },
                uc.OpCode.spare_code => return .{},
                uc.OpCode.save_xmm128, uc.OpCode.save_xmm128_far => {
                    const off = if (op == uc.OpCode.save_xmm128) @as(u64, codeAt(codes_bytes, i + 1).int()) * 16 else farOperand(codes_bytes, i);
                    const addr = frame_base +% off;
                    var buf: [16]u8 = undefined;
                    if (map.read(addr, &buf) != buf.len) return .missed(addr, buf.len);
                    regs.setBytes(block, xmmCode(op_info), &buf);
                },
                uc.OpCode.push_machframe => {
                    // found by stepping through kernel code after an exception (the reference's note)
                    if (op_info > 1) return .{};
                    const sp_adj = rsp + @as(u64, if (op_info == 1) 8 else 0);
                    const ip = map.readInt(u64, sp_adj) orelse return .missed(sp_adj, 8);
                    const ss = map.readInt(u16, sp_adj + 8) orelse return .missed(sp_adj + 8, 2);
                    const rflags = map.readInt(u64, sp_adj + 16) orelse return .missed(sp_adj + 16, 8);
                    const sp = map.readInt(u64, sp_adj + 24) orelse return .missed(sp_adj + 24, 8);
                    regs.set(block, .rip, ip);
                    regs.set(block, .ss, ss);
                    regs.set(block, .rflags, rflags);
                    regs.set(block, .rsp, sp);
                    did_machframe.* = true;
                },
                else => {},
            }
        }

        // a chained entry's codes follow, after this one's
        if ((info.flags() & uc.UnwindInfoFlag.chained) == 0) break;
        const chained_vaddr = base + info_off + @sizeOf(uc.UnwindInfo) + uc.codesSize(info.codes_num);
        last = pdata;
        pdata = readStruct(IntelPdata, map, chained_vaddr) orelse return .missed(chained_vaddr, @sizeOf(IntelPdata));
    }
    return .{ .status = .good };
}

fn codeAt(codes: []const u8, i: usize) uc.UnwindCode {
    return .{ .off_in_prolog = codes[i * 2], .flags = codes[i * 2 + 1] };
}

/// The 32-bit operand in the two slots after slot `i`.
fn farOperand(codes: []const u8, i: usize) u64 {
    return @as(u64, codeAt(codes, i + 1).int()) + (@as(u64, codeAt(codes, i + 2).int()) << 16);
}

fn xmmCode(n: u4) RegCode {
    return @fromBackingInt(@backingInt(RegCode.xmm0) + @as(u8, n));
}
