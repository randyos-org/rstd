//! What the registers of a function's parameters held as it began, found
//! in the code of its caller and in its own, for debug information that
//! does not say. By the calls of x64 Windows. A caller decodes both
//! functions into `Inst`s; an answer is given only where the code shows
//! it, and there is none otherwise. Not of the RAD Debugger, which has
//! nothing like it.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const argument = @import("argument.zig").argument;
pub const home = @import("home.zig").home;
pub const Home = @import("home.zig").Home;
pub const isUnchanged = @import("home.zig").isUnchanged;
pub const Place = @import("kept.zig").Place;
pub const isKept = @import("kept.zig").isKept;

/// A general register by its number in instructions: 0 rax, 1 rcx, 2 rdx,
/// 3 rbx, 4 rsp, 5 rbp, 6 rsi, 7 rdi, then r8 to r15.
pub const Reg = u4;
pub const rsp: Reg = 4;
pub const rbp: Reg = 5;

pub fn bit(r: Reg) u16 {
    return @as(u16, 1) << r;
}

/// The registers a called function gives back as it found them.
pub const kept_regs: u16 = bit(3) | bit(rsp) | bit(rbp) | bit(6) | bit(7) | bit(12) | bit(13) | bit(14) | bit(15);
pub const volatile_regs: u16 = ~kept_regs;

/// Memory at a register and an offset.
pub const Slot = struct {
    base: Reg,
    off: i64,
    size: u8,

    pub fn overlaps(a: Slot, off: i64, size: u8) bool {
        return a.off < off + size and off < a.off + a.size;
    }
};

/// Where a value comes from.
pub const Source = union(enum) {
    constant: u64,
    /// The low `size` bytes of the register's value and `off` together, the
    /// rest zero.
    register: Value,
    /// `size` bytes read, the rest zero.
    memory: Slot,
    /// As `register`, of what the register held as the function itself
    /// began: it only passed it on.
    given: Value,

    pub const Value = struct { reg: Reg, size: u8 = 8, off: i64 = 0 };
};

/// What an instruction does, as far as it matters here.
pub const Inst = struct {
    addr: u64,
    size: u8,
    flow: Flow = .next,
    /// The registers it writes, whole or in part; of a call,
    /// `volatile_regs`.
    writes: u16 = 0,
    /// Set where it gives one register a value of `Source` and does no more.
    load: ?struct { reg: Reg, source: Source } = null,
    writes_memory: bool = false,
    /// Where it writes, where that is a register and an offset.
    store: ?struct { slot: Slot, reg: ?Reg = null } = null,
    /// What it adds to the stack pointer; null for what is not known.
    sp_delta: ?i64 = 0,
    /// An address it makes of a register and an index, which `load` cannot
    /// say.
    indexed_base: ?Reg = null,

    pub const Flow = union(enum) {
        next,
        /// To an address, or on.
        branch: u64,
        jump: u64,
        /// A jump to an address that is not known.
        jump_unknown,
        /// Out of the function: a return, or a jump through a pointer to
        /// another one.
        leave,
        call: Callee,
        /// An address of code taken, where an exception may go on.
        code_address: u64,
    };

    pub const Callee = union(enum) {
        addr: u64,
        /// Through what the source gives.
        source: Source,
        /// Through the pointer at an address.
        pointer: u64,
        unknown,
    };

    pub fn end(i: *const Inst) u64 {
        return i.addr + i.size;
    }

    /// Whether it makes `rbp`, which in a function that `hasFramePointer`
    /// is the frame's.
    pub fn makesFrame(i: *const Inst) bool {
        const l = i.load orelse return false;
        return l.reg == rbp;
    }

    /// The stack address it makes, for others to write through.
    pub fn takes(i: *const Inst) ?struct { base: Reg, off: i64 } {
        if (i.indexed_base) |b| return .{ .base = b, .off = std.math.minInt(i64) };
        const l = i.load orelse return null;
        return switch (l.source) {
            .register => |r| .{ .base = r.reg, .off = r.off },
            else => null,
        };
    }
};

/// A function decoded: all of its instructions by address, those of code
/// placed apart included.
pub const Function = struct {
    insts: []const Inst,
    /// The addresses its jumps go to, sorted.
    targets: []const u64,
    /// A jump of it goes to an address that is not known, so that any
    /// instruction may be a target.
    unknown_targets: bool,
    /// The stack pointer at each instruction, from what it was before the
    /// call of the function; null for one that no path is seen to. Empty
    /// where it is not the same on every path, or not known.
    stack: []const ?i64,

    /// `insts` are of one function, sorted by address; not empty.
    pub fn init(arena: Allocator, insts: []const Inst) Allocator.Error!Function {
        var targets: std.ArrayList(u64) = .empty;
        var unknown = false;
        for (insts) |*i| switch (i.flow) {
            .branch, .jump, .code_address => |t| try targets.append(arena, t),
            .jump_unknown => unknown = true,
            else => {},
        };
        std.mem.sort(u64, targets.items, {}, std.sort.asc(u64));
        var f: Function = .{ .insts = insts, .targets = targets.items, .unknown_targets = unknown, .stack = &.{} };
        f.stack = try stackOf(arena, &f) orelse &.{};
        return f;
    }

    fn stackOf(arena: Allocator, f: *const Function) Allocator.Error!?[]const ?i64 {
        if (f.unknown_targets) return null;
        const out = try arena.alloc(?i64, f.insts.len);
        @memset(out, null);
        var work: std.ArrayList(struct { n: usize, sp: i64 }) = .empty;
        // the return address is pushed
        try work.append(arena, .{ .n = 0, .sp = -8 });
        while (work.pop()) |w| {
            if (out[w.n]) |sp| {
                if (sp != w.sp) return null;
                continue;
            }
            out[w.n] = w.sp;
            const i = &f.insts[w.n];
            const sp = w.sp + (i.sp_delta orelse return null);
            const on = switch (i.flow) {
                .jump, .jump_unknown, .leave => false,
                else => true,
            };
            if (on and w.n + 1 < f.insts.len and f.insts[w.n + 1].addr == i.end()) try work.append(arena, .{ .n = w.n + 1, .sp = sp });
            switch (i.flow) {
                .branch, .jump => |t| if (f.indexOf(t)) |n| try work.append(arena, .{ .n = n, .sp = sp }),
                else => {},
            }
        }
        return out;
    }

    fn indexOf(f: *const Function, addr: u64) ?usize {
        return std.sort.binarySearch(Inst, f.insts, addr, struct {
            fn order(a: u64, i: Inst) std.math.Order {
                return std.math.order(a, i.addr);
            }
        }.order);
    }

    /// Whether a jump goes to `addr`.
    pub fn isTarget(f: *const Function, addr: u64) bool {
        return f.unknown_targets or std.sort.binarySearch(u64, f.targets, addr, struct {
            fn order(a: u64, b: u64) std.math.Order {
                return std.math.order(a, b);
            }
        }.order) != null;
    }

    /// Whether it may begin again without a call: a jump to its start, as
    /// one of its calls at its end is made.
    pub fn restarts(f: *const Function) bool {
        return f.isTarget(f.insts[0].addr);
    }

    /// The index of the call that returns to `return_addr`.
    pub fn callBefore(f: *const Function, return_addr: u64) ?usize {
        for (f.insts, 0..) |*i, n| {
            if (i.end() == return_addr and i.flow == .call) return n;
        }
        return null;
    }

    /// Whether the instruction `n` runs right after the one before it and
    /// only then.
    pub fn follows(f: *const Function, n: usize) bool {
        if (n == 0 or f.isTarget(f.insts[n].addr)) return false;
        const before = &f.insts[n - 1];
        return before.end() == f.insts[n].addr and switch (before.flow) {
            .next, .branch, .call, .code_address => true,
            .jump, .jump_unknown, .leave => false,
        };
    }

    /// Whether `rbp` is the frame's: written once from the stack pointer,
    /// and otherwise only put back.
    pub fn hasFramePointer(f: *const Function) bool {
        var made = false;
        for (f.insts) |*i| {
            if (i.writes & bit(rbp) == 0) continue;
            // `pop rbp`
            if (i.sp_delta) |d| if (d > 0) continue;
            const l = i.load orelse return false;
            if (made or l.reg != rbp or l.source != .register or l.source.register.reg != rsp or l.source.register.size != 8) return false;
            made = true;
        }
        return made;
    }
};

test {
    _ = @import("../_test/entry.zig");
}
