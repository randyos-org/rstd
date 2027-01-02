//! The x86-64 level of the running CPU: `cpuid` and the state the OS saves
//! (XCR0), as std's `zig/system/x86.zig` and LLVM's `Host.cpp` read them.
//! `probe` reads the registers, `levelOf` decides from them, so tests feed it
//! recorded values.

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const levels = rstd.cpu.levels;
// the BLAS's instructions, one copy of the assembly (design.md, "Runtime CPU dispatch")
const blas_x86 = @import("../math/kernels/blas/cpu/detect/x86.zig");

const Feature = std.Target.x86.Feature;
const Level = levels.X86;

/// What `levelOf` reads, zero where a leaf is missing.
pub const Registers = struct {
    leaf1_ecx: u32 = 0,
    leaf7_ebx: u32 = 0,
    /// CPUID.80000001h:ECX
    ext1_ecx: u32 = 0,
    /// XCR0's low half, where CPUID reports OSXSAVE
    xcr0: u32 = 0,
};

const Word = enum { leaf1_ecx, leaf7_ebx, ext1_ecx };
const Bit = struct { word: Word, bit: u5 };

/// Where CPUID reports `f`, for the features of `levels.adds`.
fn bitOf(f: Feature) ?Bit {
    return switch (f) {
        .sse3 => .{ .word = .leaf1_ecx, .bit = 0 },
        .ssse3 => .{ .word = .leaf1_ecx, .bit = 9 },
        .fma => .{ .word = .leaf1_ecx, .bit = 12 },
        .cx16 => .{ .word = .leaf1_ecx, .bit = 13 },
        .sse4_1 => .{ .word = .leaf1_ecx, .bit = 19 },
        // CRC32 is SSE4.2's
        .sse4_2, .crc32 => .{ .word = .leaf1_ecx, .bit = 20 },
        .movbe => .{ .word = .leaf1_ecx, .bit = 22 },
        .popcnt => .{ .word = .leaf1_ecx, .bit = 23 },
        .xsave => .{ .word = .leaf1_ecx, .bit = 26 },
        .avx => .{ .word = .leaf1_ecx, .bit = 28 },
        .f16c => .{ .word = .leaf1_ecx, .bit = 29 },
        .bmi => .{ .word = .leaf7_ebx, .bit = 3 },
        .avx2 => .{ .word = .leaf7_ebx, .bit = 5 },
        .bmi2 => .{ .word = .leaf7_ebx, .bit = 8 },
        .avx512f => .{ .word = .leaf7_ebx, .bit = 16 },
        .avx512dq => .{ .word = .leaf7_ebx, .bit = 17 },
        .avx512cd => .{ .word = .leaf7_ebx, .bit = 28 },
        .avx512bw => .{ .word = .leaf7_ebx, .bit = 30 },
        .avx512vl => .{ .word = .leaf7_ebx, .bit = 31 },
        .sahf => .{ .word = .ext1_ecx, .bit = 0 },
        // ABM's LZCNT
        .lzcnt => .{ .word = .ext1_ecx, .bit = 5 },
        else => null,
    };
}

/// Whether CPUID in `r` reports `f`.
pub fn has(r: Registers, f: Feature) bool {
    const b = bitOf(f) orelse return false;
    const word = switch (b.word) {
        .leaf1_ecx => r.leaf1_ecx,
        .leaf7_ebx => r.leaf7_ebx,
        .ext1_ecx => r.ext1_ecx,
    };
    return word & (@as(u32, 1) << b.bit) != 0;
}

/// CPUID.1:ECX's OSXSAVE: the OS has turned XSAVE on, so `xgetbv` may run.
const osxsave_bit = 27;
/// XCR0's SSE and AVX state (XMM, YMM), which v3 needs saved.
const ymm_state: u32 = 0b110;
/// XCR0's opmask, ZMM_Hi256 and Hi16_ZMM state, which v4 needs saved too.
const zmm_state: u32 = 0b1110_0000;

/// Whether the OS saves the registers `level` uses.
fn stateSaved(r: Registers, level: Level) bool {
    const os = r.leaf1_ecx & (@as(u32, 1) << osxsave_bit) != 0;
    return switch (level) {
        .v1, .v2 => true,
        .v3 => os and r.xcr0 & ymm_state == ymm_state,
        // macOS saves the ZMM state lazily, on first use (std and LLVM take it as saved)
        .v4 => os and r.xcr0 & ymm_state == ymm_state and
            (sysinfo.target.os.tag.isDarwin() or r.xcr0 & zmm_state == zmm_state),
    };
}

/// The highest level whose features, and those of every level below, `r`
/// reports and the OS saves.
pub fn levelOf(r: Registers) Level {
    var best: Level = .v1;
    for ([_]Level{ .v2, .v3, .v4 }) |level| {
        if (!stateSaved(r, level)) return best;
        for (levels.adds(level)) |f| {
            if (!has(r, f)) return best;
        }
        best = level;
    }
    return best;
}

/// Reads the registers `levelOf` decides from, on the running CPU.
pub fn probe() Registers {
    var r: Registers = .{};
    const max = blas_x86.cpuid(0, 0).eax;
    if (max >= 1) {
        const leaf1 = blas_x86.cpuid(1, 0);
        r.leaf1_ecx = leaf1.ecx;
        if (leaf1.ecx & (@as(u32, 1) << osxsave_bit) != 0) r.xcr0 = blas_x86.xgetbv();
    }
    if (max >= 7) r.leaf7_ebx = blas_x86.cpuid(7, 0).ebx;
    // a CPU without extended leaves can answer 0x80000000 with a basic leaf
    const ext_max = blas_x86.cpuid(0x80000000, 0).eax;
    if (ext_max & 0x80000000 != 0 and ext_max >= 0x80000001) r.ext1_ecx = blas_x86.cpuid(0x80000001, 0).ecx;
    return r;
}

test {
    _ = @import("_test/x86.zig");
}
