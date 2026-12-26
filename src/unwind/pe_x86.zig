//! The x86 unwinder of PE images, which have no `.pdata`. Where the debug
//! information tells the frame (`x86_frames.zig`) it is taken from there;
//! else a frame's caller is found by the chain of frame pointers, `ebp` where
//! the caller's is and the return address after it, and by the return address
//! at the stack pointer where the thread is stopped before its function has
//! made its frame. A thread's own frame that is at its function's end is run
//! to its return. Without debug information a function compiled without a
//! frame pointer is passed over, its caller with it. RSTD's own; the RAD
//! Debugger unwinds no x86.

const std = @import("std");
const unwind = @import("__root__.zig");
const arch_mod = @import("../arch/__root__.zig");
const bytes = @import("../bytes.zig");
const code = @import("x86_code.zig");
const frames = @import("x86_frames.zig");
const regs = @import("pe_x64_regs.zig");

const MemoryMap = unwind.MemoryMap;
const StepResult = unwind.StepResult;
const Regs = code.Regs;
const Reg = frames.Reg;

/// The most bytes read of the code, from the byte before the instruction on.
const window = 6;

/// The most of the stack that is searched for a return address, in words.
const max_search = 1024;

/// How far a function is with its frame.
const State = enum {
    /// `ebp` is the frame's.
    made,
    /// The caller's `ebp` is on the stack, above the return address's place.
    pushed,
    /// The return address is on top of the stack.
    bare,
};

/// The state of the frame at the instruction `text` begins with, `before` the
/// byte before it.
fn stateAt(before: u8, text: []const u8) State {
    const push = 0x55;
    if (movesFrame(text)) return if (before == push) .pushed else .made;
    // `mov edi, edi`, which a function that may be patched begins with
    const rest = if (std.mem.startsWith(u8, text, &.{ 0x8b, 0xff })) text[2..] else text;
    return if (rest.len != 0 and rest[0] == push and movesFrame(rest[1..])) .bare else .made;
}

/// `mov ebp, esp`, of either encoding.
fn movesFrame(text: []const u8) bool {
    return std.mem.startsWith(u8, text, &.{ 0x8b, 0xec }) or std.mem.startsWith(u8, text, &.{ 0x89, 0xe5 });
}

const codes = [_]arch_mod.x64.RegCode{ .rax, .rcx, .rdx, .rbx, .rsp, .rbp, .rsi, .rdi };

/// One frame's step; see `unwind.step`.
pub fn step(map: *const MemoryMap, module: unwind.ModuleInfo, block: []u8) StepResult {
    if (block.len < @sizeOf(arch_mod.x64.RegBlock)) return .{};
    const ip: u32 = @truncate(regs.get(block, .rip));
    var r: Regs = undefined;
    for (&r, codes) |*v, c| v.* = @truncate(regs.get(block, c));

    if (module.is_top and ip != 0) switch (code.runToReturn(map, ip, r)) {
        .not_an_end => {},
        .missed => |m| if (!map.isAbsent(m.at)) return .missed(m.at, m.size),
        .returned => |to| {
            set(block, to.ip, to.regs);
            return .{ .status = .good };
        },
    };
    // a frame above is at the instruction after its call, which may be the
    // next function's first
    const base: u32 = @truncate(module.base_vaddr);
    if (module.frames.find(ip -% base -% @intFromBool(!module.is_top))) |rule| {
        if (byRule(map, module, rule, r, block)) |result| return result;
    }
    return byFramePointer(map, module, ip, r, block);
}

fn set(block: []u8, ip: u32, r: Regs) void {
    regs.set(block, .rip, ip);
    for (r, codes) |v, c| regs.set(block, c, v);
}

/// The step `rule` tells; null where it leads to no return address.
fn byRule(map: *const MemoryMap, module: unwind.ModuleInfo, rule: frames.Rule, r: Regs, block: []u8) ?StepResult {
    const from: u32 = if (@backingInt(rule.reg) < r.len) r[@backingInt(rule.reg)] else return null;
    const sp = r[@backingInt(Reg.esp)];
    const base = from +% @as(u32, @bitCast(rule.offset));
    const cfa = switch (rule.cfa) {
        .none, .outermost, _ => return null,
        .register => base,
        .memory => map.readInt(u32, base) orelse return if (map.isAbsent(base)) null else .missed(base, 4),
        .search => switch (search(map, module, sp +% @as(u32, @bitCast(rule.offset)))) {
            .found => |at| at +% 4,
            .missed => |m| return m,
            .none => return null,
        },
    };
    // the stack grows down: a caller's frame is above
    if (cfa < sp +| 4) return null;
    const ip = map.readInt(u32, cfa - 4) orelse return if (map.isAbsent(cfa - 4)) null else .missed(cfa - 4, 4);
    var out = r;
    for (frames.kept, 0..) |reg, i| {
        const bit = @as(u8, 1) << @intCast(i);
        if (rule.saved & bit == 0) continue;
        const at = (if (rule.by_register & bit != 0) from else cfa) +% @as(u32, @bitCast(rule.at[i]));
        out[@backingInt(reg)] = map.readInt(u32, at) orelse return if (map.isAbsent(at)) null else .missed(at, 4);
    }
    out[@backingInt(Reg.esp)] = cfa;
    set(block, ip, out);
    return .{ .status = .good };
}

const Search = union(enum) { found: u32, missed: StepResult, none };

/// The address of the first return address from `start` up: a word that is
/// in a module, after a call.
fn search(map: *const MemoryMap, module: unwind.ModuleInfo, start: u32) Search {
    var at = start;
    for (0..max_search) |_| {
        const v = map.readInt(u32, at) orelse return if (map.isAbsent(at)) .none else .{ .missed = .missed(at, 4) };
        if (inModule(module, v)) {
            var before: [7]u8 = undefined;
            const from = v -| before.len;
            if (map.read(from, &before) == before.len) {
                if (code.followsCall(&before)) return .{ .found = at };
                // code that cannot be read, as a dump may lack it, is taken for a call
            } else if (map.isAbsent(from)) return .{ .found = at } else return .{ .missed = .missed(from, before.len) };
        }
        at = std.math.add(u32, at, 4) catch return .none;
    }
    return .none;
}

fn inModule(module: unwind.ModuleInfo, vaddr: u32) bool {
    for (module.images) |r| if (r.contains(vaddr)) return true;
    return false;
}

fn byFramePointer(map: *const MemoryMap, module: unwind.ModuleInfo, ip: u32, r: Regs, block: []u8) StepResult {
    const sp = r[@backingInt(Reg.esp)];
    // a call to nothing has pushed the return address alone
    var state: State = if (module.is_top and ip == 0) .bare else .made;
    if (module.is_top and ip != 0) {
        var buf: [window]u8 = undefined;
        const n: usize = @intCast(map.read(ip - 1, &buf));
        if (n >= 2) {
            state = stateAt(buf[0], buf[1..n]);
        } else if (map.isAbsent(ip - 1) and !inModule(module, ip)) {
            // a call to where there is nothing, too
            state = .bare;
        } else return .missed(ip - 1, window);
    }
    const at = switch (state) {
        .bare => sp,
        .pushed => sp +% 4,
        .made => r[@backingInt(Reg.ebp)] +% 4,
    };
    var out = r;
    if (state != .bare) {
        if (at < 4 or at - 4 < sp) return .{};
        out[@backingInt(Reg.ebp)] = map.readInt(u32, at - 4) orelse return .missed(at - 4, 8);
    }
    const to = map.readInt(u32, at) orelse return .missed(at, 4);
    out[@backingInt(Reg.esp)] = at +% 4;
    set(block, to, out);
    return .{ .status = .good };
}
