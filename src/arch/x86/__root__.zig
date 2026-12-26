//! x86: a 32-bit thread's registers, kept in the x64 register block under
//! the x64 codes, so that what stores and copies registers serves both: each
//! is the lower half of the x64 register it is there, and those of the block
//! that x86 has not are nameless. RSTD's own; the RAD Debugger has no x86
//! registers.

const std = @import("std");
const arch = @import("../__root__.zig");
const x64 = @import("../x64/__root__.zig");

pub const wincontext = @import("wincontext.zig");

const RegCode = x64.RegCode;
const count = x64.reg_code_count;

/// The general registers and the flags, which x64 has as parts of its own.
const halves = [_]struct { x64: RegCode, x86: RegCode }{
    .{ .x64 = .rax, .x86 = .eax },
    .{ .x64 = .rcx, .x86 = .ecx },
    .{ .x64 = .rdx, .x86 = .edx },
    .{ .x64 = .rbx, .x86 = .ebx },
    .{ .x64 = .rsp, .x86 = .esp },
    .{ .x64 = .rbp, .x86 = .ebp },
    .{ .x64 = .rsi, .x86 = .esi },
    .{ .x64 = .rdi, .x86 = .edi },
    .{ .x64 = .rflags, .x86 = .eflags },
};

/// The x86 code of the x64 register `code`, for a register both have.
pub fn fromX64(code: RegCode) RegCode {
    for (halves) |h| if (h.x64 == code) return h.x86;
    return code;
}

/// `b`, the registers of an x64 thread that runs 32-bit code, without what
/// that code has not.
pub fn fromX64Block(b: *const x64.RegBlock) x64.RegBlock {
    var out = b.*;
    inline for (.{ "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "rip" }) |n| @field(out, n) = @as(u32, @truncate(@field(b, n)));
    inline for (.{ "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15", "fsbase", "gsbase" }) |n| @field(out, n) = 0;
    for (out.zmm[8..]) |*z| z.* = .{ .u64 = @splat(0) };
    return out;
}

/// Whether x86 has nothing of `code`'s.
fn isX64Only(code: RegCode) bool {
    const name = @tagName(code);
    switch (code) {
        .nil, .fsbase, .gsbase, .rflags, .cetmsr, .cetssp, .sil, .dil, .bpl, .spl => return true,
        .rip => return false,
        else => {},
    }
    if (name[0] == 'r') return true;
    for ([_][]const u8{ "xmm", "ymm", "zmm" }) |v| {
        if (std.mem.startsWith(u8, name, v)) return (std.fmt.parseInt(u8, name[v.len..], 10) catch unreachable) >= 8;
    }
    return false;
}

const Tables = struct {
    ranges: [count]arch.Range = @splat(.{}),
    names: [count][]const u8 = @splat(""),
    bases: [count]arch.RegCode = @splat(0),
    is_vector: [count]bool = @splat(false),
};

const tables: Tables = blk: {
    @setEvalBranchQuota(100_000);
    var t: Tables = .{};
    for (1..count) |i| {
        const code: RegCode = @fromBackingInt(i);
        if (isX64Only(code)) continue;
        var range = x64.reg_ranges[i];
        t.names[i] = if (code == .rip) "eip" else @tagName(code);
        t.is_vector[i] = x64.reg_is_vector[i];
        switch (code) {
            .rip, .fip, .fdp, .dr0, .dr1, .dr2, .dr3, .dr4, .dr5, .dr6, .dr7 => range.max = range.min + 4,
            .eax, .ecx, .edx, .ebx, .esp, .ebp, .esi, .edi, .eflags => {},
            else => t.bases[i] = @backingInt(fromX64(@fromBackingInt(x64.reg_bases[i]))),
        }
        t.ranges[i] = range;
    }
    break :blk t;
};

pub const info: arch.Info = .{
    .reg_block_size = @sizeOf(x64.RegBlock),
    .ip_code = @backingInt(RegCode.rip),
    .sp_code = @backingInt(RegCode.esp),
    .trap = &.{0xcc},
    .ranges = &tables.ranges,
    .names = &tables.names,
    .bases = &tables.bases,
    .is_vector = &tables.is_vector,
};

test {
    _ = @import("_test/x86.zig");
}
