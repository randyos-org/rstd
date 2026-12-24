//! Whether a parameter still is what it was as its function began, by the
//! registers the debug information says it was in.

const entry = @import("__root__.zig");

const Function = entry.Function;
const Reg = entry.Reg;
const bit = entry.bit;

/// The code, up to `max`, in which a parameter is in the register `reg`;
/// null for a place that is not a register.
pub const Place = struct { min: u64, max: u64, reg: ?Reg };

/// Whether nothing in `f` is seen to change the parameter at `places`:
/// none of its registers is written while it is in it, and each after the
/// first gets it as a plain copy from the one before. What a compiler
/// computed without a place of the parameter's own is not seen.
pub fn isKept(f: *const Function, places: []const Place) bool {
    for (places) |p| {
        const reg = p.reg orelse return false;
        for (f.insts) |*i| {
            // the one that ends the place may write it
            if (i.addr >= p.min and i.end() < p.max and i.writes & bit(reg) != 0) return false;
        }
        if (p.min == f.insts[0].addr) continue;
        if (!copied(f, places, p.min, reg)) return false;
    }
    return true;
}

/// Whether the instruction before `at` copies the parameter to `reg`, or
/// `reg` had it already.
fn copied(f: *const Function, places: []const Place, at: u64, reg: Reg) bool {
    for (places) |p| if (p.max == at and p.reg == reg) return true;
    for (f.insts) |*i| {
        if (i.end() != at) continue;
        const l = i.load orelse return false;
        if (l.reg != reg or l.source != .register) return false;
        const r = l.source.register;
        if (r.off != 0) return false;
        for (places) |p| {
            if (p.min <= i.addr and i.addr < p.max and p.reg == r.reg) return true;
        }
        return false;
    }
    return false;
}
