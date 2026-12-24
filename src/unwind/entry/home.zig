//! A parameter's register where the function stored it as it began: the
//! four slots a caller leaves above the return address for that.

const std = @import("std");
const entry = @import("__root__.zig");

const Function = entry.Function;
const Reg = entry.Reg;
const bit = entry.bit;

/// Bytes stored at `off` from the frame's canonical address, the stack
/// pointer before the call.
pub const Home = struct { off: i64, size: u8 };

/// Where the function has its register `reg` as it began, for one stopped
/// at `ip`. Null unless it stored it at its own slot in the straight code
/// it begins with, before `ip`, and nothing else in it writes there.
pub fn home(f: *const Function, ip: u64, reg: Reg) ?Home {
    const slot: i64 = switch (reg) {
        1 => 0,
        2 => 8,
        8 => 16,
        9 => 24,
        else => return null,
    };
    if (f.stack.len == 0) return null;
    const at = stored(f, slot, reg) orelse return null;
    if (ip < f.insts[at].end() and ip >= f.insts[0].addr) return null;
    const size = (f.insts[at].store orelse return null).slot.size;

    const has_frame = f.hasFramePointer();
    const frame: ?i64 = if (has_frame) for (f.insts, f.stack) |*i, sp| {
        if (!i.makesFrame()) continue;
        const l = i.load orelse return null;
        break (sp orelse return null) + l.source.register.off;
    } else null else null;
    for (f.insts, f.stack, 0..) |*i, sp, n| {
        if (n == at) continue;
        if (i.takes()) |a| if (isFrames(a.base, frame) and !(has_frame and i.makesFrame())) {
            // an object of the function's own ends below the return address
            if (a.off == std.math.minInt(i64) or (baseOf(a.base, sp, frame) orelse return null) + a.off >= 0) return null;
        };
        const s = (i.store orelse continue).slot;
        if (!isFrames(s.base, frame)) continue;
        const off = (baseOf(s.base, sp, frame) orelse return null) + s.off;
        if (off < slot + size and slot < off + s.size) return null;
    }
    return .{ .off = slot, .size = size };
}

fn isFrames(base: Reg, frame: ?i64) bool {
    return base == entry.rsp or (base == entry.rbp and frame != null);
}

fn baseOf(base: Reg, sp: ?i64, frame: ?i64) ?i64 {
    return if (base == entry.rsp) sp else frame;
}

/// The instruction of the straight code `f` begins with that stores `reg`,
/// not written yet, at `slot`.
fn stored(f: *const Function, slot: i64, reg: Reg) ?usize {
    for (f.insts, f.stack, 0..) |*i, at, n| {
        if (n != 0 and (!f.follows(n) or f.insts[n - 1].flow != .next)) return null;
        if (i.store) |s| {
            if (s.reg == reg and s.slot.base == entry.rsp and (at orelse return null) + s.slot.off == slot and s.slot.size >= 4) return n;
        }
        if (i.writes & bit(reg) != 0) return null;
    }
    return null;
}
