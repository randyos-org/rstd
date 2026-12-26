//! Unwinding x64 frames of an ELF image over made-up memory: by a rule, by
//! the frame pointer from each instruction of a function, and the end of a
//! stack.

const std = @import("std");
const unwind = @import("../__root__.zig");
const arch = @import("../../arch/__root__.zig");

const testing = std.testing;
const frames = unwind.x86_frames;

const code_at = 0xffffffff8100_1000;
const stack_at = 0xffffc900_0000_0000;
const caller_ip = 0xffffffff8100_2222;
const caller_bp = stack_at + 0xc0;

/// `endbr64; push rbp; mov rbp, rsp; sub rsp, 8; leave; ret`, after a `nop`.
const code = [_]u8{ 0x90, 0xf3, 0x0f, 0x1e, 0xfa, 0x55, 0x48, 0x89, 0xe5, 0x48, 0x83, 0xec, 0x08, 0xc9, 0xc3, 0x90, 0x90, 0x90, 0x90, 0x90 };

const Made = struct {
    stack: [0x100]u8 = @splat(0),
    map: unwind.MemoryMap = .{},

    fn put(m: *Made, at: usize, v: u64) void {
        std.mem.writeInt(u64, m.stack[at..][0..8], v, .little);
    }

    fn step(m: *Made, module: unwind.ModuleInfo, regs: *arch.x64.RegBlock) !u64 {
        var cfa: u64 = 0;
        try testing.expectEqual(unwind.StepStatus.failed_memory_read, unwind.step(.elf_x64, .x64, &m.map, module, 0, regs.bytes(), &cfa).status);
        try m.map.push(testing.allocator, code_at, &code);
        try m.map.push(testing.allocator, stack_at, &m.stack);
        try testing.expectEqual(unwind.StepStatus.good, unwind.step(.elf_x64, .x64, &m.map, module, 0, regs.bytes(), &cfa).status);
        return cfa;
    }
};

test "unwind: an ELF function's caller from each of its instructions" {
    for ([_]struct { u64, u64, bool }{
        .{ 1, 0, false }, // endbr64
        .{ 5, 0, false }, // push rbp
        .{ 6, 8, false }, // mov rbp, rsp
        .{ 9, 8, true }, // sub rsp, 8
        .{ 13, 16, true }, // leave
        .{ 14, 0, false }, // ret
    }) |x| {
        var m: Made = .{};
        defer m.map.deinit(testing.allocator);
        m.put(0x80, caller_ip);
        m.put(0x78, caller_bp);
        var regs: arch.x64.RegBlock = .{ .rip = code_at + x[0], .rsp = stack_at + 0x80 - x[1], .rbp = if (x[2]) stack_at + 0x78 else caller_bp };
        const cfa = try m.step(.{ .is_top = true }, &regs);
        try testing.expectEqual(caller_ip, regs.rip);
        try testing.expectEqual(caller_bp, regs.rbp);
        try testing.expectEqual(stack_at + 0x88, regs.rsp);
        try testing.expectEqual(regs.rsp, cfa);
    }
}

test "unwind: an ELF function's caller by a rule" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var rule: frames.Rule = .{ .cfa = .register, .reg = @fromBackingInt(@backingInt(frames.Reg64.rsp)), .offset = 0x40 };
    rule.save(frames.keptIndex64(.rbx) orelse return error.NotKept, -0x18, false);
    rule.save(frames.keptIndex64(.r12) orelse return error.NotKept, -0x10, false);
    var spans = [_]frames.Span{
        .{ .first = 0x1000, .opl = 0x1010, .rule = rule },
        .{ .first = 0x1010, .opl = 0x1020, .rule = .{ .cfa = .outermost } },
    };
    var b: frames.Builder = .{};
    try b.fill(arena_state.allocator(), &spans);
    // the instruction after a call that ends the function is still of its caller
    const module: unwind.ModuleInfo = .{ .base_vaddr = 0xffffffff8100_0000, .frames = b.table() };

    var m: Made = .{};
    defer m.map.deinit(testing.allocator);
    m.put(0x38, caller_ip);
    m.put(0x30, 0x1212);
    m.put(0x28, 0xbbbb);
    var regs: arch.x64.RegBlock = .{ .rip = code_at + 0x10, .rsp = stack_at, .rbp = 77, .rbx = 1, .r12 = 2, .r13 = 3 };
    const cfa = try m.step(module, &regs);
    try testing.expectEqual(stack_at + 0x40, cfa);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(0xbbbb, regs.rbx);
    try testing.expectEqual(0x1212, regs.r12);
    try testing.expectEqual(3, regs.r13);
    try testing.expectEqual(77, regs.rbp);

    // the first function of all
    regs = .{ .rip = code_at + 0x12, .rsp = stack_at + 0x50 };
    var last: u64 = 0;
    try testing.expectEqual(unwind.StepStatus.good, unwind.step(.elf_x64, .x64, &m.map, module, 0, regs.bytes(), &last).status);
    try testing.expectEqual(0, regs.rip);
}
