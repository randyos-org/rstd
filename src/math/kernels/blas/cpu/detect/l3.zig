//! Which L3 the running CPU reads through, where an instruction says: on x86
//! the APIC ID over the count of logical CPUs one L3 serves (CPUID leaf 4 on
//! Intel, 0x8000001D on AMD and Hygon, as the Intel SDM vol. 2A `CPUID` and
//! AMD's APM vol. 3 appendix E give them; Linux's `cacheinfo.c` reads the
//! same). Elsewhere nothing says, and one L3 is assumed.

const std = @import("std");
const sysinfo = @import("builtin");
const x86 = @import("x86.zig");

const is_x86 = switch (sysinfo.target.cpu.arch) {
    .x86_64, .x86 => true,
    else => false,
};

/// The APIC ID bits below the L3's own; null where nothing says.
pub fn shift() ?u5 {
    if (comptime !is_x86) return null;
    const leaf0 = x86.cpuid(0, 0);
    // "Auth" of "AuthenticAMD", "Hygo" of "HygonGenuine"
    const amd = leaf0.ebx == 0x68747541 or leaf0.ebx == 0x6f677948;
    const leaf: u32 = if (amd) 0x8000001d else 4;
    if (amd) {
        // TOPOEXT (CPUID.80000001h:ECX[22]) enables the leaf
        if (x86.cpuid(0x80000000, 0).eax < leaf or x86.cpuid(0x80000001, 0).ecx & (1 << 22) == 0) return null;
    } else if (leaf0.eax < leaf) return null;
    for (0..16) |sub| {
        const r = x86.cpuid(leaf, @intCast(sub));
        // EAX[4:0] the type, 0 past the last cache; EAX[7:5] the level
        if (r.eax & 0x1f == 0) return null;
        if ((r.eax >> 5) & 0x7 != 3) continue;
        // EAX[25:14]: the logical CPUs it serves, less one
        return @intCast(std.math.log2_int_ceil(u32, ((r.eax >> 14) & 0xfff) + 1));
    }
    return null;
}

/// The L3 of the CPU running the caller, given `shift()`; 0 where that is
/// null. Not dense where APIC IDs skip.
pub fn here(s: ?u5) u32 {
    if (comptime !is_x86) return 0;
    const bits = s orelse return 0;
    // the x2APIC ID (CPUID.0Bh:EDX) where the leaf is, else CPUID.1:EBX[31:24]
    const id = if (x86.cpuid(0, 0).eax >= 0xb) x86.cpuid(0xb, 0).edx else x86.cpuid(1, 0).ebx >> 24;
    return id >> bits;
}
