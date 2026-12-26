//! Architectures as a debugger sees them: a register block per architecture,
//! its registers' names and byte ranges in the block, and the instruction
//! and stack pointers read and written through those ranges. A port of the
//! RAD Debugger's `src/arch/arch.h`, `arch.c` and its `Arch` (from
//! `src/base/base_core.h`), commit d33d0a49 of EpicGames/raddebugger; MIT,
//! Copyright (c) Epic Games Tools. x64 has registers (`x64`), as there, and
//! x86 (`x86`), which the reference lacks.

const std = @import("std");

pub const x64 = @import("x64/__root__.zig");
pub const x86 = @import("x86/__root__.zig");
const rdi_ = @import("rdi.zig");

pub const fromRdiArch = rdi_.fromRdiArch;
pub const rdi_reg_code_from_x64 = rdi_.rdi_reg_code_from_x64;
pub const rdiFromRegCodeTable = rdi_.rdiFromRegCodeTable;
pub const regCodeFromRdi = rdi_.regCodeFromRdi;

/// The reference's `Arch`.
pub const Arch = enum(u8) {
    null,
    x64,
    x86,
    arm64,
    arm32,

    /// The size of an address; `bit_size_from_arch`.
    pub fn bitSize(arch: Arch) u32 {
        return switch (arch) {
            .x64, .arm64 => 64,
            .x86, .arm32 => 32,
            .null => 0,
        };
    }

    /// `byte_size_from_arch`.
    pub fn byteSize(arch: Arch) u32 {
        return arch.bitSize() / 8;
    }

    /// The architecture of a COFF machine type; `arch_from_coff_machine`
    /// (`src/coff/coff.c`).
    pub fn fromCoffMachine(machine: std.coff.IMAGE.FILE.MACHINE) Arch {
        return switch (machine) {
            .I386 => .x86,
            .AMD64 => .x64,
            .ARM => .arm32,
            .ARM64 => .arm64,
            else => .null,
        };
    }
};

/// A register's code, an index into an `Info`'s tables; 0 is no register.
pub const RegCode = u8;

/// A byte range `[min, max)` in a register block; `Rng1U16`.
pub const Range = struct {
    min: u16 = 0,
    max: u16 = 0,

    pub fn len(r: Range) u16 {
        return if (r.max > r.min) r.max - r.min else 0;
    }
};

/// What generic code knows of an architecture; `ARCH_Info`.
pub const Info = struct {
    reg_block_size: u16 = 0,
    ip_code: RegCode = 0,
    sp_code: RegCode = 0,
    /// The trap instruction's bytes.
    trap: []const u8 = "",
    /// Per register code: its bytes in the block.
    ranges: []const Range = &.{.{}},
    names: []const []const u8 = &.{""},
    /// The register a code aliases part of, or 0.
    bases: []const RegCode = &.{0},
    is_vector: []const bool = &.{false},

    pub fn regCodeCount(info: *const Info) usize {
        return info.ranges.len;
    }
};

/// An architecture with no registers; `arch_info_nil`.
pub const info_nil: Info = .{};

const x64_info: Info = .{
    .reg_block_size = @sizeOf(x64.RegBlock),
    .ip_code = @backingInt(x64.RegCode.rip),
    .sp_code = @backingInt(x64.RegCode.rsp),
    .trap = &.{0xcc},
    .ranges = &x64.reg_ranges,
    .names = &x64.reg_names,
    .bases = &x64.reg_bases,
    .is_vector = &x64.reg_is_vector,
};

/// `arch_info_from_arch`.
pub fn infoFromArch(arch: Arch) *const Info {
    return switch (arch) {
        .x64 => &x64_info,
        .x86 => &x86.info,
        .null, .arm64, .arm32 => &info_nil,
    };
}

/// The code of the register named `name`, or 0; `arch_reg_code_from_name`.
pub fn regCodeFromName(info: *const Info, name: []const u8) RegCode {
    for (info.names, 0..) |n, code| {
        if (std.mem.eql(u8, n, name)) return @intCast(code);
    }
    return 0;
}

fn legal(info: *const Info, range: Range) ?Range {
    const hi = @min(range.max, info.reg_block_size);
    if (hi <= range.min) return null;
    return .{ .min = range.min, .max = hi };
}

/// Copies the part of `range` inside the block to the start of `dst`;
/// false where none of it is; `arch_reg_block_read_range`.
pub fn readRange(info: *const Info, block: []const u8, range: Range, dst: []u8) bool {
    const r = legal(info, range) orelse return false;
    const n = @min(r.len(), dst.len, block.len -| r.min);
    if (n == 0) return false;
    @memcpy(dst[0..n], block[r.min..][0..n]);
    return true;
}

/// Copies the start of `src` to the part of `range` inside the block;
/// `arch_reg_block_write_range`.
pub fn writeRange(info: *const Info, block: []u8, range: Range, src: []const u8) bool {
    const r = legal(info, range) orelse return false;
    const n = @min(r.len(), src.len, block.len -| r.min);
    if (n == 0) return false;
    @memcpy(block[r.min..][0..n], src[0..n]);
    return true;
}

// register blocks hold the target's little-endian values
fn readCode(info: *const Info, block: []const u8, code: RegCode) u64 {
    var buf: [8]u8 = @splat(0);
    if (code < info.regCodeCount()) _ = readRange(info, block, info.ranges[code], &buf);
    return std.mem.readInt(u64, &buf, .little);
}

fn writeCode(info: *const Info, block: []u8, code: RegCode, v: u64) bool {
    if (code >= info.regCodeCount()) return false;
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, v, .little);
    return writeRange(info, block, info.ranges[code], &buf);
}

/// `arch_ip_from_reg_block`.
pub fn ipFromBlock(info: *const Info, block: []const u8) u64 {
    return readCode(info, block, info.ip_code);
}

/// `arch_sp_from_reg_block`.
pub fn spFromBlock(info: *const Info, block: []const u8) u64 {
    return readCode(info, block, info.sp_code);
}

/// `arch_reg_block_write_ip`.
pub fn writeIp(info: *const Info, block: []u8, ip: u64) bool {
    return writeCode(info, block, info.ip_code, ip);
}

/// `arch_reg_block_write_sp`.
pub fn writeSp(info: *const Info, block: []u8, sp: u64) bool {
    return writeCode(info, block, info.sp_code, sp);
}

test {
    _ = x64;
    _ = x86;
    _ = @import("_test/arch.zig");
}
