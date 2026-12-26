//! A parameter's register where the function stored it as it began: the
//! four slots a caller leaves above the return address for that, or a
//! variable of the function's own.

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

    // an object of the function's own ends below the return address
    return if (isLeft(f, at, slot, size, 0, std.math.maxInt(i64))) .{ .off = slot, .size = size } else null;
}

/// Whether the parameter whose place is the `size` bytes at `off` from the
/// frame's canonical address, as the debug information says, still is what
/// the function was given, for one stopped at `ip`: the straight code it
/// begins with stores it there, or the caller did, on the stack, and nothing
/// else in it writes there or makes an address of it.
pub fn isUnchanged(f: *const Function, ip: u64, off: i64, size: u8) bool {
    if (f.stack.len == 0 or size == 0) return false;
    if (off >= home_size) return isLeft(f, null, off, size, off, off + size);
    const at = storedAt(f, off, size) orelse return false;
    if (ip < f.insts[at].end() and ip >= f.insts[0].addr) return false;
    return isLeft(f, at, off, size, off, off + size);
}

/// The four slots.
const home_size = 32;

/// Whether no instruction but `at` stores in the `size` bytes at `slot`, and
/// none makes an address from `from` up to `to`.
fn isLeft(f: *const Function, at: ?usize, slot: i64, size: u8, from: i64, to: i64) bool {
    const has_frame = f.hasFramePointer();
    const frame = if (has_frame) frameOf(f) orelse return false else null;
    for (f.insts, f.stack, 0..) |*i, sp, n| {
        if (n == at) continue;
        if (i.takes()) |a| if (isFrames(a.base, frame) and !(has_frame and i.makesFrame())) {
            if (a.off == std.math.minInt(i64)) return false;
            const taken = (baseOf(a.base, sp, frame) orelse return false) + a.off;
            if (taken >= from and taken < to) return false;
        };
        const s = (i.store orelse continue).slot;
        if (!isFrames(s.base, frame)) continue;
        const off = (baseOf(s.base, sp, frame) orelse return false) + s.off;
        if (off < slot + size and slot < off + s.size) return false;
    }
    return true;
}

/// Where the frame pointer of `f`, which has one, points.
fn frameOf(f: *const Function) ?i64 {
    for (f.insts, f.stack) |*i, sp| {
        if (!i.makesFrame()) continue;
        const l = i.load orelse return null;
        return (sp orelse return null) + l.source.register.off;
    }
    return null;
}

/// The first instruction of the straight code `f` begins with that stores
/// all of the `size` bytes at `slot`.
fn storedAt(f: *const Function, slot: i64, size: u8) ?usize {
    var frame: ?i64 = null;
    for (f.insts, f.stack, 0..) |*i, sp, n| {
        if (n != 0 and (!f.follows(n) or f.insts[n - 1].flow != .next)) return null;
        if (i.makesFrame() and f.hasFramePointer()) frame = frameOf(f);
        const s = (i.store orelse continue).slot;
        if (!isFrames(s.base, frame)) continue;
        const off = (baseOf(s.base, sp, frame) orelse return null) + s.off;
        if (off <= slot and slot + size <= off + s.size) return n;
    }
    return null;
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
