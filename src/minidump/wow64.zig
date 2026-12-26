//! The 32-bit side of a minidump that a 64-bit program wrote of a 32-bit
//! one, which is the x64 processor's as a whole: each thread's x86
//! registers, where WOW64 keeps them, and its thread information block. RSTD's
//! own; the RAD Debugger reads no such dump.

const std = @import("std");
const arch = @import("../arch/__root__.zig");
const Dump = @import("Dump.zig");

const x64 = arch.x64;
const x86 = arch.x86;

/// The code segment of 32-bit code in a 64-bit Windows.
const cs32 = 0x23;

/// `TlsSlots[WOW64_TLS_CPURESERVED]` of a `TEB`: where the x86 processor's
/// state is while 64-bit code runs.
const cpu_slot = 0x1480 + 8;

/// Whether the program is of 32 bits, though the dump is of x64.
pub fn is(d: *const Dump) bool {
    for (d.modules) |m| if (std.ascii.eqlIgnoreCase(std.fs.path.basenameWindows(m.path), "wow64.dll")) return true;
    return false;
}

/// The x86 registers of the thread whose block is `teb`, stopped with the
/// x64 ones `native`: those very ones in 32-bit code, else what WOW64 put
/// aside when it was left; null where the dump does not have that.
pub fn registers(d: *const Dump, teb: u64, native: *const x64.RegBlock) ?x64.RegBlock {
    if (native.cs == cs32) return x86.fromX64Block(native);
    const area = value(u64, d, teb +% cpu_slot) orelse return null;
    // a WOW64_CPURESERVED, two 16-bit fields before the CONTEXT
    var context: [x86.wincontext.size]u8 = undefined;
    if (d.read(area +% 4, &context) != context.len) return null;
    var out: x64.RegBlock = .{};
    return if (x86.wincontext.read(&out, &context) and out.cs == cs32) out else null;
}

/// The 32-bit information block of the thread whose 64-bit one is `teb`,
/// where that one's exception list points; 0 where the dump does not say.
pub fn threadBlock(d: *const Dump, teb: u64) u64 {
    const at = value(u64, d, teb) orelse return 0;
    // NT_TIB32's Self
    return if (value(u32, d, at +% 0x18)) |self| if (self == at) at else 0 else 0;
}

fn value(comptime T: type, d: *const Dump, vaddr: u64) ?T {
    var out: T = undefined;
    return if (d.read(vaddr, std.mem.asBytes(&out)) == @sizeOf(T)) out else null;
}
