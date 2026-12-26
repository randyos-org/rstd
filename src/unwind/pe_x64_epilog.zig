//! A frame stopped in an x64 epilog: recognized by its machine code, as
//! the rules for epilogs allow it to be formed, and unwound by running the
//! rest of it on the registers. The epilog parts of the RAD Debugger's
//! `pe_x64_uwnd_step` (`pe/x64/unwind/pe_x64_unwind.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const unwind = @import("__root__.zig");
const regs = @import("pe_x64_regs.zig");
const format = @import("../pe/format.zig");

const MemoryMap = unwind.MemoryMap;
const StepResult = unwind.StepResult;

/// How much code at the instruction pointer is read to tell an epilog.
pub const instruction_data_cap = 256;

fn byteAt(code: []const u8, off: u64) ?u8 {
    return if (off < code.len) code[@intCast(off)] else null;
}

fn intAt(comptime T: type, code: []const u8, off: u64) ?T {
    if (off > code.len or code.len - off < @sizeOf(T)) return null;
    return std.mem.readInt(T, code[@intCast(off)..][0..@sizeOf(T)], .little);
}

/// Whether `code`, read at the instruction pointer `rip` of a function
/// whose `.pdata` entry is `pdata`, is an epilog: an optional stack
/// release (`add` or `lea` into rsp), pops, then a `ret`, a `rep ret` or a
/// `jmp` out of the function at its end.
pub fn isEpilog(code: []const u8, rip: u64, base_vaddr: u64, pdata: format.IntelPdata) bool {
    if (code.len < 4) return false;
    var off: u64 = 0;
    const inst = code[0..4];
    if ((inst[0] & 0xf8) == 0x48) {
        switch (inst[1]) {
            // add $nnnn,%rsp
            0x81 => if (inst[0] == 0x48 and inst[2] == 0xc4) {
                off += 7;
            } else return false,
            // add $n,%rsp
            0x83 => if (inst[0] == 0x48 and inst[2] == 0xc4) {
                off += 4;
            } else return false,
            // lea n(reg),%rsp
            0x8d => {
                if ((inst[0] & 0x06) != 0 or ((inst[2] >> 3) & 0x07) != 0x04 or (inst[2] & 0x07) == 0x04) return false;
                switch (inst[2] >> 6) {
                    1 => off += 4,
                    2 => off += 7,
                    else => return false,
                }
            },
            else => {},
        }
    }
    while (true) {
        var b = byteAt(code, off) orelse return false;
        off += 1;
        // a REX prefix: the next byte says what it is
        if ((b & 0xf0) == 0x40) {
            b = byteAt(code, off) orelse return false;
            off += 1;
        }
        switch (b) {
            // pop
            0x58...0x5f => {},
            // ret
            0xc2, 0xc3 => return true,
            // jmp nnnn: an epilog when it leaves the function at its end. The
            // reference compares the offset from rip with the function's end
            // offset, which only matches a function at the image's start.
            0xe9 => {
                const imm = intAt(i32, code, off) orelse 0;
                const next_vaddr = regs.addSigned(rip + off + 4, imm);
                const next_voff = next_vaddr -% base_vaddr;
                return (next_voff < pdata.voff_first or pdata.voff_one_past_last <= next_voff) and off + 4 == pdata.voff_one_past_last;
            },
            // rep; ret (for an AMD64 prediction bug)
            0xf3 => return if (byteAt(code, off)) |next| next == 0xc3 else false,
            else => return false,
        }
    }
}

/// Runs the epilog in `code` on `block`, reading the stack from `map`.
/// `.good` once a `ret` has moved rip and rsp; a step that ends early
/// leaves `block` changed in part and is an error or a failed read.
pub fn unwindEpilog(code: []const u8, map: *const MemoryMap, block: []u8) StepResult {
    var off: u64 = 0;
    while (true) {
        var b = byteAt(code, off) orelse return .{};
        off += 1;
        var rex: u8 = 0;
        if ((b & 0xf0) == 0x40) {
            rex = b & 0xf;
            b = byteAt(code, off) orelse return .{};
            off += 1;
        }
        const rsp = regs.get(block, .rsp);
        switch (b) {
            // pop
            0x58...0x5f => {
                const value = map.readInt(u64, rsp) orelse return .missed(rsp, 8);
                regs.set(block, regs.gprCode(@intCast((b - 0x58) + (rex & 1) * 8)), value);
                regs.set(block, .rsp, rsp +% 8);
            },
            // add $nnnn,%rsp
            0x81 => {
                off += 1;
                const imm = intAt(i32, code, off) orelse return .{};
                off += 4;
                regs.set(block, .rsp, regs.addSigned(rsp, imm));
            },
            // add $n,%rsp
            0x83 => {
                off += 1;
                const imm = intAt(i8, code, off) orelse return .{};
                off += 1;
                regs.set(block, .rsp, regs.addSigned(rsp, imm));
            },
            // lea imm8/imm32(reg),%rsp
            0x8d => {
                const modrm = byteAt(code, off) orelse return .{};
                off += 1;
                const reg_value = regs.get(block, regs.gprCode(@intCast((modrm & 7) + (rex & 1) * 8)));
                var imm: i32 = 0;
                if ((modrm >> 6) == 1) {
                    imm = intAt(i8, code, off) orelse return .{};
                    off += 1;
                } else {
                    imm = intAt(i32, code, off) orelse return .{};
                    off += 4;
                }
                regs.set(block, .rsp, regs.addSigned(reg_value, imm));
            },
            // ret $nn
            0xc2 => {
                const new_ip = map.readInt(u64, rsp) orelse return .missed(rsp, 8);
                const imm = intAt(u16, code, off) orelse return .{};
                regs.set(block, .rip, new_ip);
                regs.set(block, .rsp, rsp +% 8 +% imm);
                return .{ .status = .good };
            },
            // ret
            0xc3 => {
                const new_ip = map.readInt(u64, rsp) orelse return .missed(rsp, 8);
                regs.set(block, .rip, new_ip);
                regs.set(block, .rsp, rsp +% 8);
                return .{ .status = .good };
            },
            // rep; ret, jmp nnnn, jmp n: the reference leaves the registers
            // as they are ("no guess implementation")
            else => return .{ .status = .good },
        }
    }
}
