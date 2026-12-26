//! The x64 unwinder of ELF images, which have no `.pdata`: by the call frame
//! information the debug information kept (`x86_frames.zig`); without a rule,
//! by the chain of frame pointers, `rbp` where the caller's is and the return
//! address after it, and by the return address at the stack pointer where
//! the thread is stopped before its function has made its frame or as it
//! returns. RSTD's own; the RAD Debugger's reads `.eh_frame` as it goes.

const std = @import("std");
const unwind = @import("__root__.zig");
const arch_mod = @import("../arch/__root__.zig");
const frames = @import("x86_frames.zig");
const regs = @import("pe_x64_regs.zig");

const MemoryMap = unwind.MemoryMap;
const StepResult = unwind.StepResult;
const RegCode = arch_mod.x64.RegCode;

/// The most bytes read of the code at an instruction.
const window = 8;

/// One frame's step; see `unwind.step`. After the outermost frame the
/// instruction pointer is 0.
pub fn step(map: *const MemoryMap, module: unwind.ModuleInfo, block: []u8) StepResult {
    if (block.len < @sizeOf(arch_mod.x64.RegBlock)) return .{};
    const ip = regs.get(block, .rip);
    // a frame above is at the instruction after its call, which may be the
    // next function's first
    if (module.frames.find(ip -% module.base_vaddr -% @intFromBool(!module.is_top))) |rule| {
        if (byRule(map, rule, block)) |result| return result;
    }
    return byFramePointer(map, module, ip, block);
}

fn code(reg: frames.Reg64) ?RegCode {
    return switch (reg) {
        .rax => .rax,
        .rdx => .rdx,
        .rcx => .rcx,
        .rbx => .rbx,
        .rsi => .rsi,
        .rdi => .rdi,
        .rbp => .rbp,
        .rsp => .rsp,
        .r8 => .r8,
        .r9 => .r9,
        .r10 => .r10,
        .r11 => .r11,
        .r12 => .r12,
        .r13 => .r13,
        .r14 => .r14,
        .r15 => .r15,
        _ => null,
    };
}

/// The step `rule` tells; null where it leads to no return address.
fn byRule(map: *const MemoryMap, rule: frames.Rule, block: []u8) ?StepResult {
    const sp = regs.get(block, .rsp);
    const from = regs.get(block, code(@fromBackingInt(@backingInt(rule.reg))) orelse return null);
    const base = regs.addSigned(from, rule.offset);
    const cfa = switch (rule.cfa) {
        .none, .search, _ => return null,
        .outermost => {
            regs.set(block, .rip, 0);
            return .{ .status = .good };
        },
        .register => base,
        .memory => map.readInt(u64, base) orelse return if (map.isAbsent(base)) null else .missed(base, 8),
    };
    // the stack grows down: a caller's frame is above
    if (cfa < sp +| 8) return null;
    const ip = map.readInt(u64, cfa - 8) orelse return if (map.isAbsent(cfa - 8)) null else .missed(cfa - 8, 8);
    var values: [frames.kept64.len]?u64 = @splat(null);
    for (&values, 0..) |*v, i| {
        const bit = @as(u8, 1) << @intCast(i);
        if (rule.saved & bit == 0) continue;
        const at = regs.addSigned(if (rule.by_register & bit != 0) from else cfa, rule.at[i]);
        v.* = map.readInt(u64, at) orelse return if (map.isAbsent(at)) null else .missed(at, 8);
    }
    for (values, frames.kept64) |v, reg| regs.set(block, code(reg) orelse continue, v orelse continue);
    regs.set(block, .rsp, cfa);
    regs.set(block, .rip, ip);
    return .{ .status = .good };
}

/// How far a function is with its frame, as in `pe_x86.zig`.
const State = enum { made, pushed, bare };

fn stateAt(before: u8, text: []const u8) State {
    const push = 0x55;
    const ret = 0xc3;
    if (movesFrame(text)) return if (before == push) .pushed else .made;
    // `endbr64`, where an indirect call may lead
    const rest = if (std.mem.startsWith(u8, text, &.{ 0xf3, 0x0f, 0x1e, 0xfa })) text[4..] else text;
    if (rest.len == 0) return .made;
    return if (rest[0] == ret or (rest[0] == push and movesFrame(rest[1..]))) .bare else .made;
}

/// `mov rbp, rsp`, of either encoding.
fn movesFrame(text: []const u8) bool {
    return std.mem.startsWith(u8, text, &.{ 0x48, 0x89, 0xe5 }) or std.mem.startsWith(u8, text, &.{ 0x48, 0x8b, 0xec });
}

fn byFramePointer(map: *const MemoryMap, module: unwind.ModuleInfo, ip: u64, block: []u8) StepResult {
    const sp = regs.get(block, .rsp);
    // a call to nothing has pushed the return address alone
    var state: State = if (module.is_top and ip == 0) .bare else .made;
    if (module.is_top and ip != 0) {
        var buf: [1 + window]u8 = undefined;
        const n: usize = @intCast(map.read(ip - 1, &buf));
        if (n < 2) return .missed(ip - 1, buf.len);
        state = stateAt(buf[0], buf[1..n]);
    }
    const at = switch (state) {
        .bare => sp,
        .pushed => sp +% 8,
        .made => regs.get(block, .rbp) +% 8,
    };
    const caller_bp = if (state == .bare) null else bp: {
        if (at < 8 or at - 8 < sp) return .{};
        break :bp map.readInt(u64, at - 8) orelse return .missed(at - 8, 16);
    };
    const to = map.readInt(u64, at) orelse return .missed(at, 8);
    if (caller_bp) |v| regs.set(block, .rbp, v);
    regs.set(block, .rsp, at +% 8);
    regs.set(block, .rip, to);
    return .{ .status = .good };
}
