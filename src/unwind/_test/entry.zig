//! What a function was given, over instructions written out by hand.

const std = @import("std");
const entry = @import("../entry/__root__.zig");

const testing = std.testing;
const Inst = entry.Inst;
const Reg = entry.Reg;
const Source = entry.Source;
const bit = entry.bit;

const rax: Reg = 0;
const rcx: Reg = 1;
const rdx: Reg = 2;
const rbx: Reg = 3;
const rsp = entry.rsp;
const rbp = entry.rbp;
const base = 0x1000;

/// A function of `insts`, each 4 bytes from `base` on.
const Made = struct {
    arena: std.heap.ArenaAllocator,
    f: entry.Function,

    fn init(insts: []const Inst) !Made {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer arena.deinit();
        const own = try arena.allocator().dupe(Inst, insts);
        for (own, 0..) |*i, n| {
            i.addr = at(n);
            i.size = 4;
        }
        return .{ .f = try .init(arena.allocator(), own), .arena = arena };
    }

    fn deinit(m: *Made) void {
        m.arena.deinit();
    }
};

fn at(n: usize) u64 {
    return base + n * 4;
}

fn load(reg: Reg, source: Source) Inst {
    return .{ .addr = 0, .size = 0, .writes = bit(reg), .load = .{ .reg = reg, .source = source } };
}

fn copy(to: Reg, from: Reg) Inst {
    return load(to, .{ .register = .{ .reg = from } });
}

fn other(writes: u16) Inst {
    return .{ .addr = 0, .size = 0, .writes = writes };
}

fn flow(x: Inst.Flow) Inst {
    return .{ .addr = 0, .size = 0, .flow = x, .writes = if (x == .call) entry.volatile_regs else 0 };
}

fn store(b: Reg, off: i64, size: u8, reg: ?Reg) Inst {
    return .{ .addr = 0, .size = 0, .writes_memory = true, .store = .{ .slot = .{ .base = b, .off = off, .size = size }, .reg = reg } };
}

fn stack(delta: ?i64) Inst {
    return .{ .addr = 0, .size = 0, .writes = bit(rsp), .sp_delta = delta };
}

const call = flow(.{ .call = .unknown });

/// What the last instruction, a call, passes in rcx.
fn passed(insts: []const Inst) !?Source {
    var m: Made = try .init(insts);
    defer m.deinit();
    return entry.argument(&m.f, at(insts.len), rcx);
}

test "entry: what a call passes" {
    try testing.expectEqual(Source{ .constant = 14 }, (try passed(&.{ load(rcx, .{ .constant = 14 }), other(bit(rdx)), call })).?);
    try testing.expectEqual(Source{ .register = .{ .reg = rbx } }, (try passed(&.{ copy(rcx, rbx), call })).?);
    // through another register, narrowed, with a sum on the way
    try testing.expectEqual(Source{ .register = .{ .reg = rbx, .size = 4, .off = 3 } }, (try passed(&.{
        load(rax, .{ .register = .{ .reg = rbx, .off = 3 } }), load(rcx, .{ .register = .{ .reg = rax, .size = 4 } }), call,
    })).?);
    try testing.expectEqual(Source{ .constant = 0xFFFF_FFFE }, (try passed(&.{
        load(rax, .{ .constant = 1 }), load(rcx, .{ .register = .{ .reg = rax, .size = 4, .off = -3 } }), call,
    })).?);
    // an address in the frame
    try testing.expectEqual(Source{ .register = .{ .reg = rsp, .off = 0x30 } }, (try passed(&.{ load(rcx, .{ .register = .{ .reg = rsp, .off = 0x30 } }), call })).?);
    // a branch away does not matter
    try testing.expectEqual(Source{ .constant = 14 }, (try passed(&.{ load(rcx, .{ .constant = 14 }), flow(.{ .branch = 0x9000 }), call })).?);
}

test "entry: what a function was given passed on" {
    try testing.expectEqual(Source{ .given = .{ .reg = rcx } }, (try passed(&.{ other(bit(rdx)), call })).?);
    try testing.expectEqual(Source{ .given = .{ .reg = rdx, .size = 4, .off = 1 } }, (try passed(&.{ load(rcx, .{ .register = .{ .reg = rdx, .size = 4, .off = 1 } }), other(bit(rdx)), call })).?);
    // not where the code to the call may begin elsewhere, or begins again
    try testing.expectEqual(null, try passed(&.{ other(0), flow(.{ .branch = at(3) }), other(0), call }));
    try testing.expectEqual(null, try passed(&.{ other(0), flow(.{ .branch = at(0) }), call }));
    try testing.expectEqual(null, try passed(&.{ call, call }));
}

test "entry: what a call passes that cannot be shown" {
    const c = load(rcx, .{ .constant = 14 });
    // made by what is not followed
    try testing.expectEqual(null, try passed(&.{ c, other(bit(rcx)), call }));
    // a call between, which keeps no such register
    try testing.expectEqual(null, try passed(&.{ c, call, call }));
    // the register it is copied from is written before the call
    try testing.expectEqual(null, try passed(&.{ copy(rcx, rbx), other(bit(rbx)), call }));
    try testing.expectEqual(null, try passed(&.{ load(rcx, .{ .register = .{ .reg = rsp, .off = 8 } }), stack(-8), call }));
    // a part, then a sum
    try testing.expectEqual(null, try passed(&.{ load(rax, .{ .register = .{ .reg = rbx, .size = 4 } }), load(rcx, .{ .register = .{ .reg = rax, .off = 1 } }), call }));
    // jumps to between them, to the call, or to nobody knows where
    try testing.expectEqual(null, try passed(&.{ flow(.{ .branch = at(2) }), c, other(0), call }));
    try testing.expectEqual(null, try passed(&.{ flow(.{ .branch = at(2) }), c, call }));
    try testing.expectEqual(null, try passed(&.{ flow(.jump_unknown), c, call }));
    try testing.expectEqual(null, try passed(&.{ flow(.{ .code_address = at(2) }), c, call }));
    try testing.expectEqual(null, try passed(&.{ c, flow(.{ .jump = at(2) }), call }));
    // one to what makes the value is fine
    try testing.expect(try passed(&.{ flow(.{ .branch = at(1) }), c, call }) != null);
    // no call there
    var m: Made = try .init(&.{ c, other(0) });
    defer m.deinit();
    try testing.expectEqual(null, entry.argument(&m.f, at(2), rcx));
    try testing.expectEqual(null, entry.argument(&m.f, 0x9999, rcx));
}

test "entry: a slot of the caller's frame" {
    const slot: Source = .{ .memory = .{ .base = rsp, .off = 0x40, .size = 8 } };
    const l = load(rcx, slot);
    try testing.expectEqual(slot, (try passed(&.{ l, call })).?);
    // a store beside it
    try testing.expectEqual(slot, (try passed(&.{ l, store(rsp, 0x20, 8, rax), store(rsp, 0x48, 4, null), call })).?);
    try testing.expectEqual(null, try passed(&.{ l, store(rsp, 0x44, 4, null), call }));
    // one to anywhere
    try testing.expectEqual(null, try passed(&.{ l, store(rax, 0, 8, null), call }));
    // the called function's own slots, and memory that is not the frame's
    try testing.expectEqual(null, try passed(&.{ load(rcx, .{ .memory = .{ .base = rsp, .off = 8, .size = 8 } }), call }));
    try testing.expectEqual(null, try passed(&.{ load(rcx, .{ .memory = .{ .base = rbx, .off = 0x40, .size = 8 } }), call }));
    try testing.expectEqual(null, try passed(&.{ load(rcx, .{ .memory = .{ .base = rbp, .off = -8, .size = 8 } }), call }));
    // its address is taken, or that of something it may be in
    const taken = load(rax, .{ .register = .{ .reg = rsp, .off = 0x30 } });
    try testing.expectEqual(null, try passed(&.{ taken, l, call }));
    const after = load(rax, .{ .register = .{ .reg = rsp, .off = 0x48 } });
    try testing.expectEqual(slot, (try passed(&.{ after, l, call })).?);
    try testing.expectEqual(null, try passed(&.{ .{ .addr = 0, .size = 0, .writes = bit(rax), .indexed_base = rsp }, l, call }));
    // with a frame pointer
    const framed: Source = .{ .memory = .{ .base = rbp, .off = -8, .size = 4 } };
    try testing.expectEqual(framed, (try passed(&.{ copy(rbp, rsp), load(rcx, framed), call })).?);
}

fn homeOf(insts: []const Inst, ip: usize) !?entry.Home {
    var m: Made = try .init(insts);
    defer m.deinit();
    return entry.home(&m.f, at(ip), rcx);
}

test "entry: a register stored at its home" {
    const first = store(rsp, 8, 8, rcx);
    const want: entry.Home = .{ .off = 0, .size = 8 };
    const ret = flow(.leave);
    try testing.expectEqual(want, (try homeOf(&.{ first, stack(-0x28), call, stack(0x28), ret }, 3)).?);
    // after the frame is made
    try testing.expectEqual(want, (try homeOf(&.{ stack(-0x28), store(rsp, 0x30, 8, rcx), call, stack(0x28), ret }, 3)).?);
    // not there yet, after a branch, of a register written before
    try testing.expectEqual(null, try homeOf(&.{ first, ret }, 0));
    try testing.expectEqual(null, try homeOf(&.{ flow(.{ .branch = 0x9000 }), first, ret }, 2));
    try testing.expectEqual(null, try homeOf(&.{ other(bit(rcx)), first, ret }, 2));
    // written again: by the body, past another way out
    try testing.expectEqual(null, try homeOf(&.{ first, stack(-0x28), store(rsp, 0x34, 4, rax), stack(0x28), ret }, 3));
    try testing.expectEqual(null, try homeOf(&.{ first, stack(-0x28), flow(.{ .branch = at(5) }), stack(0x28), ret, store(rsp, 0x30, 8, rax), stack(0x28), ret }, 6));
    // its address taken; one of a local is not
    try testing.expectEqual(null, try homeOf(&.{ first, load(rax, .{ .register = .{ .reg = rsp, .off = 8 } }), ret }, 2));
    try testing.expectEqual(want, (try homeOf(&.{ first, stack(-0x28), load(rax, .{ .register = .{ .reg = rsp, .off = 0x20 } }), stack(0x28), ret }, 3)).?);
    // a frame of a size that is not known, or not the same on two ways
    try testing.expectEqual(null, try homeOf(&.{ first, stack(null), ret }, 2));
    try testing.expectEqual(null, try homeOf(&.{ first, flow(.{ .branch = at(3) }), stack(-8), other(0), ret }, 3));
}

test "entry: whether a parameter was changed" {
    const insts = [_]Inst{ copy(rbx, rcx), other(bit(rcx)), other(bit(rbx)), flow(.leave) };
    var m: Made = try .init(&insts);
    defer m.deinit();
    const f = &m.f;
    // in rcx, then a copy of it in rbx, each until it is written
    const first: entry.Place = .{ .min = at(0), .max = at(2), .reg = rcx };
    try testing.expect(entry.isKept(f, &.{first}));
    try testing.expect(entry.isKept(f, &.{ first, .{ .min = at(1), .max = at(3), .reg = rbx } }));
    // still the parameter after a write
    try testing.expect(!entry.isKept(f, &.{ first, .{ .min = at(1), .max = at(4), .reg = rbx } }));
    // a new value in another register, or in memory
    try testing.expect(!entry.isKept(f, &.{ first, .{ .min = at(3), .max = at(4), .reg = rbx } }));
    try testing.expect(!entry.isKept(f, &.{ first, .{ .min = at(1), .max = at(3), .reg = null } }));
}

test "entry: a function that begins again" {
    var again: Made = try .init(&.{ other(0), flow(.{ .jump = at(0) }) });
    defer again.deinit();
    try testing.expect(again.f.restarts());
    var once: Made = try .init(&.{ other(0), flow(.{ .jump = at(1) }) });
    defer once.deinit();
    try testing.expect(!once.f.restarts());
}

/// Whether the eight bytes at `off` are as a function was given them, which
/// makes a frame of 0x28 bytes and then does `insts`.
fn unchanged(off: i64, insts: []const Inst) !bool {
    const all = try std.mem.concat(testing.allocator, Inst, &.{ &.{stack(-0x28)}, insts, &.{ stack(0x28), flow(.leave) } });
    defer testing.allocator.free(all);
    var m: Made = try .init(all);
    defer m.deinit();
    return entry.isUnchanged(&m.f, at(all.len - 1), off, 8);
}

test "entry: a parameter in a variable of the function's own" {
    // the frame ends at -0x30, so the variable at -0x10 is at rsp + 0x20
    const put = store(rsp, 0x20, 8, rcx);
    try testing.expect(try unchanged(-0x10, &.{ put, call }));
    // one not kept in a general register
    try testing.expect(try unchanged(-0x10, &.{ store(rsp, 0x20, 8, null), call }));
    // stored again, in part, or its address made, or that of what is there
    try testing.expect(!try unchanged(-0x10, &.{ put, call, store(rsp, 0x24, 4, rax) }));
    try testing.expect(!try unchanged(-0x10, &.{ put, load(rax, .{ .register = .{ .reg = rsp, .off = 0x20 } }), call }));
    try testing.expect(!try unchanged(-0x10, &.{ put, load(rax, .{ .register = .{ .reg = rsp, .off = 0x24 } }), call }));
    // the address of another variable
    try testing.expect(try unchanged(-0x10, &.{ put, load(rax, .{ .register = .{ .reg = rsp, .off = 0x18 } }), call }));
    // only a part stored, or not as it begins
    try testing.expect(!try unchanged(-0x10, &.{ store(rsp, 0x20, 4, rcx), call }));
    try testing.expect(!try unchanged(-0x10, &.{ call, put }));
}

test "entry: a parameter given on the stack" {
    // at 0x20 from the canonical address, rsp + 0x50
    try testing.expect(try unchanged(0x20, &.{ load(rax, .{ .memory = .{ .base = rsp, .off = 0x50, .size = 8 } }), call }));
    try testing.expect(!try unchanged(0x20, &.{ call, store(rsp, 0x50, 4, rax) }));
    try testing.expect(!try unchanged(0x20, &.{load(rax, .{ .register = .{ .reg = rsp, .off = 0x50 } })}));
    try testing.expect(try unchanged(0x20, &.{ store(rsp, 0x58, 8, rax), load(rax, .{ .register = .{ .reg = rsp, .off = 0x30 } }) }));
}
