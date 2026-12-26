//! An x86 function's end run by hand: from an instruction of an epilogue,
//! which no frame data tells, to the return after it. Nothing branches in
//! between, so whatever the code is for, its thread would do the same.

const std = @import("std");
const MemoryMap = @import("MemoryMap.zig");
const frames = @import("x86_frames.zig");

const Reg = frames.Reg;

/// The general registers by their numbers.
pub const Regs = [8]u32;

pub const Result = union(enum) {
    /// The code goes on otherwise.
    not_an_end,
    /// The bytes that `map` lacks.
    missed: struct { at: u32, size: u8 },
    /// The registers in the caller after the return, but for the arguments
    /// the function takes off the stack.
    returned: struct { ip: u32, regs: Regs },
};

const max_instructions = 12;

/// Runs from `ip` with `start`.
pub fn runToReturn(map: *const MemoryMap, ip: u32, start: Regs) Result {
    var m: Machine = .{ .map = map, .at = ip, .regs = start };
    for (0..max_instructions) |_| {
        const more = m.step() catch |err| return switch (err) {
            error.Missed => .{ .missed = .{ .at = m.missed, .size = m.missed_size } },
            error.Other => .not_an_end,
        };
        if (!more) return .{ .returned = .{ .ip = m.at, .regs = m.regs } };
    }
    return .not_an_end;
}

const Machine = struct {
    map: *const MemoryMap,
    at: u32,
    regs: Regs,
    missed: u32 = 0,
    missed_size: u8 = 0,

    const Error = error{ Missed, Other };

    fn read(m: *Machine, comptime T: type, addr: u32) Error!T {
        return m.map.readInt(T, addr) orelse {
            m.missed = addr;
            m.missed_size = @sizeOf(T);
            return error.Missed;
        };
    }

    fn next(m: *Machine, comptime T: type) Error!T {
        const v = try m.read(T, m.at);
        m.at +%= @sizeOf(T);
        return v;
    }

    fn reg(m: *Machine, r: Reg) *u32 {
        return &m.regs[@backingInt(r)];
    }

    fn pop(m: *Machine) Error!u32 {
        const v = try m.read(u32, m.reg(.esp).*);
        m.reg(.esp).* +%= 4;
        return v;
    }

    fn displacement(m: *Machine, short: bool) Error!u32 {
        return if (short) @bitCast(@as(i32, try m.next(i8))) else try m.next(u32);
    }

    /// One instruction; false after a return.
    fn step(m: *Machine) Error!bool {
        const op = try m.next(u8);
        switch (op) {
            // pop
            0x58...0x5f => {
                const v = try m.pop();
                m.regs[op - 0x58] = v;
            },
            // leave
            0xc9 => {
                m.reg(.esp).* = m.reg(.ebp).*;
                m.reg(.ebp).* = try m.pop();
            },
            // ret, ret n; `rep ret` is one with a prefix
            0xc3, 0xc2 => {
                m.at = try m.pop();
                return false;
            },
            0xf3 => if (try m.next(u8) != 0xc3) return error.Other else {
                m.at = try m.pop();
                return false;
            },
            // add esp, n
            0x81, 0x83 => {
                if (try m.next(u8) != 0xc4) return error.Other;
                m.reg(.esp).* +%= try m.displacement(op == 0x83);
            },
            // lea esp, [reg + n]
            0x8d => {
                const modrm = try m.next(u8);
                const base = modrm & 7;
                const mode = modrm >> 6;
                if ((modrm >> 3) & 7 != @backingInt(Reg.esp) or mode == 0 or mode == 3) return error.Other;
                if (base == @backingInt(Reg.esp) and try m.next(u8) != 0x24) return error.Other;
                m.reg(.esp).* = m.regs[base] +% try m.displacement(mode == 1);
            },
            // mov between registers
            0x89, 0x8b => {
                const modrm = try m.next(u8);
                if (modrm >> 6 != 3) return error.Other;
                const rm = modrm & 7;
                const r = (modrm >> 3) & 7;
                if (op == 0x89) m.regs[rm] = m.regs[r] else m.regs[r] = m.regs[rm];
            },
            // a register made zero with itself
            0x31, 0x33 => {
                const modrm = try m.next(u8);
                if (modrm >> 6 != 3 or modrm & 7 != (modrm >> 3) & 7) return error.Other;
                m.regs[modrm & 7] = 0;
            },
            // vzeroupper
            0xc5 => if (try m.next(u8) != 0xf8 or try m.next(u8) != 0x77) return error.Other,
            // nop
            0x90 => {},
            else => return error.Other,
        }
        return true;
    }
};

/// Whether the bytes before `ret` end with a call, `code` being the seven
/// before it: a direct one, or through a register or memory.
pub fn followsCall(code: *const [7]u8) bool {
    if (code[2] == 0xe8) return true;
    // `ff /2`, whose length its second byte tells
    for (0..6) |i| {
        if (code[i] != 0xff) continue;
        const modrm = code[i + 1];
        if ((modrm >> 3) & 7 != 2) continue;
        const rm = modrm & 7;
        var len: usize = switch (modrm >> 6) {
            0 => if (rm == 5) 6 else 2,
            1 => 3,
            2 => 6,
            else => 2,
        };
        if (rm == 4 and modrm >> 6 != 3) {
            len += 1;
            // a scaled index alone has a displacement of four bytes
            if (modrm >> 6 == 0 and i + 2 < 7 and code[i + 2] & 7 == 5) len += 4;
        }
        if (i + len == 7) return true;
    }
    return false;
}
