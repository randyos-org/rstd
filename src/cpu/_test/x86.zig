//! `levelOf` on recorded and made-up registers.

const std = @import("std");
const rstd = @import("rstd");
const x86 = rstd.cpu.x86;
const levels = rstd.cpu.levels;

const Registers = x86.Registers;

/// The bits of `fs` in their words, with OSXSAVE.
fn with(comptime fs: []const std.Target.x86.Feature, xcr0: u32) Registers {
    var r: Registers = .{ .leaf1_ecx = 1 << 27, .xcr0 = xcr0 };
    inline for (fs) |f| {
        // set each word's bit by testing one bit at a time against all ones
        inline for (.{ "leaf1_ecx", "leaf7_ebx", "ext1_ecx" }) |word| {
            for (0..32) |bit| {
                var probe: Registers = .{};
                @field(probe, word) = @as(u32, 1) << @intCast(bit);
                if (x86.has(probe, f)) @field(r, word) |= @field(probe, word);
            }
        }
    }
    return r;
}

const v2 = levels.adds(.v2);
const v3 = levels.adds(.v2) ++ levels.adds(.v3);
const v4 = levels.adds(.v2) ++ levels.adds(.v3) ++ levels.adds(.v4);
const xmm_ymm = 0b111;
const all_state = 0b1110_0111;

test "no extensions is v1" {
    try std.testing.expectEqual(levels.X86.v1, x86.levelOf(.{}));
}

test "each level's features give it" {
    try std.testing.expectEqual(levels.X86.v2, x86.levelOf(with(v2, xmm_ymm)));
    try std.testing.expectEqual(levels.X86.v3, x86.levelOf(with(v3, xmm_ymm)));
    try std.testing.expectEqual(levels.X86.v4, x86.levelOf(with(v4, all_state)));
}

test "a missing feature stops the climb" {
    var r = with(v3, xmm_ymm);
    // MOVBE: CPUID.1:ECX bit 22
    r.leaf1_ecx &= ~(@as(u32, 1) << 22);
    try std.testing.expectEqual(levels.X86.v2, x86.levelOf(r));
    var s = with(v4, all_state);
    // POPCNT: CPUID.1:ECX bit 23, a v2 feature, so nothing above v1
    s.leaf1_ecx &= ~(@as(u32, 1) << 23);
    try std.testing.expectEqual(levels.X86.v1, x86.levelOf(s));
}

test "the state the OS saves caps AVX and AVX-512" {
    // the OS saves no YMM state: AVX2 present, still v2
    try std.testing.expectEqual(levels.X86.v2, x86.levelOf(with(v4, 0b011)));
    // no ZMM state: v3 (macOS saves it lazily and counts as saved)
    const sysinfo = @import("builtin");
    const want: levels.X86 = if (sysinfo.target.os.tag.isDarwin()) .v4 else .v3;
    try std.testing.expectEqual(want, x86.levelOf(with(v4, xmm_ymm)));
    // no OSXSAVE: XCR0 cannot be read
    var r = with(v4, all_state);
    r.leaf1_ecx &= ~(@as(u32, 1) << 27);
    try std.testing.expectEqual(levels.X86.v2, x86.levelOf(r));
}

test "a recorded AMD Ryzen 7 7730U (Zen 3) is v3" {
    // read by `probe` on Windows 11, 2026-12-30
    const r: Registers = .{ .leaf1_ecx = 0xfed8320b, .leaf7_ebx = 0x219c97a9, .ext1_ecx = 0x20c023f3, .xcr0 = 0x7 };
    try std.testing.expectEqual(levels.X86.v3, x86.levelOf(r));
}
