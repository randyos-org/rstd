//! What a call passed in a register, by the caller's code before it.

const std = @import("std");
const entry = @import("__root__.zig");

const Function = entry.Function;
const Inst = entry.Inst;
const Reg = entry.Reg;
const Slot = entry.Slot;
const Source = entry.Source;
const bit = entry.bit;

/// A called function's own: the home of its four registers, at the
/// caller's stack pointer.
const home_size = 32;

/// What `reg` held as the function began that returns to `return_addr`, a
/// call in `caller`, in terms of the caller's registers as unwinding gives
/// them and of its frame's memory now. Null unless the code from what made
/// the value up to the call is straight, and what it is made of is a
/// constant, a register calls keep, a slot of the frame that nothing has
/// written since, or a register as the caller itself was given it, where
/// the code is straight from its start.
pub fn argument(caller: *const Function, return_addr: u64, reg: Reg) ?Source {
    const call = caller.callBefore(return_addr) orelse return null;
    // the value is the low `size` bytes of what `want` held, and `off`
    var want = reg;
    var size: u8 = 8;
    var off: i64 = 0;
    // the registers written from the instruction at hand to the call
    var written: u16 = 0;
    var n = call;
    while (caller.follows(n)) {
        n -= 1;
        const i = &caller.insts[n];
        if (i.writes & bit(want) == 0) {
            written |= i.writes;
            continue;
        }
        const l = i.load orelse return null;
        if (l.reg != want) return null;
        switch (l.source) {
            .constant => |c| return .{ .constant = low(c +% @as(u64, @bitCast(off)), size) },
            .register => |r| {
                // the sum of a part is not a part of the sum
                if (r.size < size and off != 0) return null;
                size = @min(size, r.size);
                off +%= r.off;
                if (entry.kept_regs & bit(r.reg) != 0 and written & bit(r.reg) == 0) {
                    return .{ .register = .{ .reg = r.reg, .size = size, .off = off } };
                }
                want = r.reg;
            },
            // of a caller's code, not of an instruction
            .given => return null,
            .memory => |m| {
                if (off != 0 or written & bit(m.base) != 0) return null;
                if (!holds(caller, m, n + 1, call)) return null;
                return .{ .memory = .{ .base = m.base, .off = m.off, .size = @min(m.size, size) } };
            },
        }
        written |= i.writes;
    }
    if (n != 0 or caller.restarts() or entry.volatile_regs & bit(want) == 0) return null;
    return .{ .given = .{ .reg = want, .size = size, .off = off } };
}

fn low(v: u64, size: u8) u64 {
    return if (size >= 8) v else v & ((@as(u64, 1) << @intCast(size * 8)) - 1);
}

/// Whether `m`, read before the instruction `first`, is a slot of the
/// frame that still has what it had: nothing up to the call writes it, and
/// nobody else has its address.
fn holds(f: *const Function, m: Slot, first: usize, call: usize) bool {
    if (m.base == entry.rsp) {
        if (m.off < home_size) return false;
    } else if (m.base != entry.rbp or !f.hasFramePointer()) return false;
    for (f.insts[first..call]) |*i| {
        if (i.flow == .call) return false;
        if (!i.writes_memory) continue;
        const s = i.store orelse return false;
        if (s.slot.base != m.base or m.overlaps(s.slot.off, s.slot.size)) return false;
    }
    const has_frame = m.base == entry.rbp or f.hasFramePointer();
    for (f.insts) |*i| {
        const a = i.takes() orelse continue;
        if (a.base != entry.rsp and !(has_frame and a.base == entry.rbp)) continue;
        // what makes the frame pointer is no address for others
        if (has_frame and i.makesFrame()) continue;
        // an object that begins before the slot may have it in it
        if (a.base != m.base or a.off < m.off + m.size) return false;
    }
    return true;
}
