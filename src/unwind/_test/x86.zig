//! Unwinding x86 frames over made-up memory: a thread stopped in a
//! function's body, and at each instruction that makes its frame or takes it
//! down.

const std = @import("std");
const unwind = @import("../__root__.zig");
const arch = @import("../../arch/__root__.zig");

const testing = std.testing;

const code_at = 0x40_1000;
const stack_at = 0x19_f000;
const caller_ip = 0x40_2222;
const caller_bp = 0x19_f0c0;

/// `mov edi, edi; push ebp; mov ebp, esp; sub esp, 8; leave; ret 4` and
/// `pop ebp; ret`.
const code = [_]u8{ 0x90, 0x8b, 0xff, 0x55, 0x8b, 0xec, 0x83, 0xec, 0x08, 0xc9, 0xc2, 0x04, 0x00, 0x90, 0x5d, 0xc3, 0x90 };

/// Where the return address is at the stop `ip_off` into `code`, `sp_off`
/// below it; the frame's `ebp` where the function has set it.
fn expectCaller(ip_off: u32, sp_off: u32, has_frame: bool) !void {
    var stack: [0x100]u8 = @splat(0);
    std.mem.writeInt(u32, stack[0x80..][0..4], caller_ip, .little);
    std.mem.writeInt(u32, stack[0x7c..][0..4], caller_bp, .little);
    var map: unwind.MemoryMap = .{};
    defer map.deinit(testing.allocator);
    var regs: arch.x64.RegBlock = .{ .rip = code_at + ip_off, .rsp = stack_at + 0x80 - sp_off, .rbp = if (has_frame) stack_at + 0x7c else caller_bp };
    var cfa: u64 = 0;
    // what it lacks is asked for
    var r = unwind.step(.pe_x86, .x86, &map, .{ .is_top = true }, 0, regs.bytes(), &cfa);
    try testing.expectEqual(unwind.StepStatus.failed_memory_read, r.status);
    try testing.expectEqual(code_at + ip_off - 1, r.missed_read.min);
    try map.push(testing.allocator, code_at, &code);
    try map.push(testing.allocator, stack_at, &stack);
    r = unwind.step(.pe_x86, .x86, &map, .{ .is_top = true }, 0, regs.bytes(), &cfa);
    try testing.expectEqual(unwind.StepStatus.good, r.status);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(caller_bp, regs.rbp);
    try testing.expectEqual(stack_at + 0x84, regs.rsp);
    try testing.expectEqual(regs.rsp, cfa);
}

test "unwind: an x86 function's caller from each of its instructions" {
    try expectCaller(1, 0, false); // mov edi, edi
    try expectCaller(3, 0, false); // push ebp
    try expectCaller(4, 4, false); // mov ebp, esp
    try expectCaller(6, 4, true); // sub esp, 8
    try expectCaller(9, 12, true); // leave
    try expectCaller(10, 0, false); // ret 4
    try expectCaller(14, 4, true); // pop ebp
    try expectCaller(15, 0, false); // ret

    // a call through a null pointer
    var stack: [8]u8 = @splat(0);
    std.mem.writeInt(u32, stack[0..4], caller_ip, .little);
    var map: unwind.MemoryMap = .{};
    defer map.deinit(testing.allocator);
    try map.push(testing.allocator, stack_at, &stack);
    var regs: arch.x64.RegBlock = .{ .rsp = stack_at, .rbp = caller_bp };
    var cfa: u64 = 0;
    try testing.expectEqual(unwind.StepStatus.good, unwind.step(.pe_x86, .x86, &map, .{ .is_top = true }, 0, regs.bytes(), &cfa).status);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(caller_bp, regs.rbp);
}

test "unwind: an x86 frame that does not go up the stack is an error" {
    var stack: [0x100]u8 = @splat(0);
    var map: unwind.MemoryMap = .{};
    defer map.deinit(testing.allocator);
    try map.push(testing.allocator, stack_at, &stack);
    var regs: arch.x64.RegBlock = .{ .rip = code_at, .rsp = stack_at + 0x80, .rbp = stack_at + 0x40 };
    var cfa: u64 = 0;
    try testing.expectEqual(unwind.StepStatus.@"error", unwind.step(.pe_x86, .x86, &map, .{}, 0, regs.bytes(), &cfa).status);
}
