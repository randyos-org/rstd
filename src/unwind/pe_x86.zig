//! The x86 unwinder of PE images, which have no `.pdata`: a frame's caller
//! by the chain of frame pointers, `ebp` where the caller's is and the
//! return address after it, and by the return address at the stack pointer
//! where the thread is stopped before its function has made its frame or
//! after it took it down. A function compiled without a frame pointer is
//! passed over, its caller with it. RSTD's own; the RAD Debugger unwinds no
//! x86.

const std = @import("std");
const unwind = @import("__root__.zig");
const arch_mod = @import("../arch/__root__.zig");
const regs = @import("pe_x64_regs.zig");

const MemoryMap = unwind.MemoryMap;
const StepResult = unwind.StepResult;

/// The most bytes read of the code, from the byte before the instruction on.
const window = 6;

/// How far a function is with its frame.
const State = enum {
    /// `ebp` is the frame's.
    made,
    /// The caller's `ebp` is on the stack, above the return address's place.
    pushed,
    /// The return address is on top of the stack.
    bare,
};

/// The state of the frame at the instruction `code` begins with, `before` the
/// byte before it.
fn stateAt(before: u8, code: []const u8) State {
    const push = 0x55;
    const pop = 0x5d;
    if (isRet(code)) return .bare;
    if (code.len != 0 and code[0] == pop and isRet(code[1..])) return .pushed;
    if (movesFrame(code)) return if (before == push) .pushed else .made;
    // `mov edi, edi`, which a function that may be patched begins with
    const rest = if (std.mem.startsWith(u8, code, &.{ 0x8b, 0xff })) code[2..] else code;
    return if (rest.len != 0 and rest[0] == push and movesFrame(rest[1..])) .bare else .made;
}

fn isRet(code: []const u8) bool {
    return code.len != 0 and (code[0] == 0xc3 or code[0] == 0xc2);
}

/// `mov ebp, esp`, of either encoding.
fn movesFrame(code: []const u8) bool {
    return std.mem.startsWith(u8, code, &.{ 0x8b, 0xec }) or std.mem.startsWith(u8, code, &.{ 0x89, 0xe5 });
}

/// One frame's step; see `unwind.step`.
pub fn step(map: *const MemoryMap, module: unwind.ModuleInfo, block: []u8) StepResult {
    if (block.len < @sizeOf(arch_mod.x64.RegBlock)) return .{};
    const ip = regs.get(block, .rip);
    const sp = regs.get(block, .rsp);
    const bp = regs.get(block, .rbp);
    // a frame above is at the instruction after its call; a call to nothing
    // has pushed the return address alone
    var state: State = if (module.is_top and ip == 0) .bare else .made;
    if (module.is_top and ip != 0) {
        var buf: [window]u8 = undefined;
        const n: usize = @intCast(map.read(ip - 1, &buf));
        if (n < 2) return .missed(ip - 1, window);
        state = stateAt(buf[0], buf[1..n]);
    }
    const at = switch (state) {
        .bare => sp,
        .pushed => sp + 4,
        .made => bp + 4,
    };
    if (state != .bare) {
        // the stack grows down: a caller's frame is above
        if (at - 4 < sp) return .{};
        regs.set(block, .rbp, map.readInt(u32, at - 4) orelse return .missed(at - 4, 8));
    }
    regs.set(block, .rip, map.readInt(u32, at) orelse return .missed(at, 4));
    regs.set(block, .rsp, at + 4);
    return .{ .status = .good };
}
