//! The demon on a 32-bit program, the tests' own built for x86: its
//! registers, traps, steps, memory and thread block as those of the
//! others.

const std = @import("std");
const debuggee = @import("rstd_demon_debuggee");
const demon = @import("../../../../demon/__root__.zig");
const arch = @import("../../../../arch/__root__.zig");
const Harness = @import("demon.zig").Harness;

const testing = std.testing;
const Event = demon.Event;

fn launch(h: *Harness, mode: []const u8) !void {
    _ = try h.d.launch(.{ .cmd_line = &.{ debuggee.path_x86, mode }, .path = "", .no_window = true, .job = h.job.handle });
}

test "demon: a 32-bit program's first events, and one handshake, at its own loader's breakpoint" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try launch(&h, "exit");
    var seen: std.ArrayList(Event) = .empty;
    const start = try h.runUntil(.{}, .handshake_complete, &seen);
    try testing.expectEqual(arch.Arch.x86, seen.items[0].arch);
    try testing.expectEqual(arch.Arch.x86, seen.items[1].arch);
    try testing.expect(seen.items[1].stack_pointer != 0 and seen.items[1].stack_pointer <= std.math.maxInt(u32));
    try testing.expect(start.instruction_pointer <= std.math.maxInt(u32));
    var regs: arch.x64.RegBlock = .{};
    try testing.expect(try h.d.readRegs(start.thread, &regs));
    try testing.expect(regs.rsp < seen.items[1].stack_pointer and regs.rsp + (1 << 20) > seen.items[1].stack_pointer);
    seen.clearRetainingCapacity();
    const exit = try h.runUntil(.{}, .exit_process, &seen);
    try testing.expectEqual(@as(u32, 7), exit.code);
    for (seen.items) |e| try testing.expect(e.kind != .handshake_complete and e.kind != .trap and e.kind != .exception);
}

test "demon: a trap in 32-bit code, a step, registers written, and a hardware breakpoint" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try launch(&h, "exit");
    const main = try h.runUntil(.{}, .load_module, null);
    // zwanzig-disable-next-line optional-unwrap -- load_module events carry their module's info
    const entry = main.address + main.module_info.?.entry_point_voff;
    _ = try h.runUntil(.{}, .handshake_complete, null);
    const at_entry = [_]demon.Trap{.{ .process = h.process, .vaddr = entry, .id = 11 }};
    const hit = try h.runUntil(.{ .traps = &at_entry }, .breakpoint, null);
    try testing.expectEqual(entry, hit.instruction_pointer);
    try testing.expectEqual(@as(u64, 11), hit.user_data);
    var regs: arch.x64.RegBlock = .{};
    try testing.expect(try h.d.readRegs(hit.thread, &regs));
    try testing.expectEqual(entry, regs.rip);

    // every general and vector register written comes back
    var changed = regs;
    changed.rbx = 0x1234_5678;
    changed.zmm[3].u8[0..32].* = @splat(0x5a);
    changed.mxcsr = 0x1f80;
    try testing.expect(try h.d.writeRegs(hit.thread, &changed));
    var got: arch.x64.RegBlock = .{};
    try testing.expect(try h.d.readRegs(hit.thread, &got));
    try testing.expectEqual(changed.rbx, got.rbx);
    try testing.expectEqualSlices(u8, changed.zmm[3].u8[0..32], got.zmm[3].u8[0..32]);
    try testing.expectEqual(entry, got.rip);
    try testing.expect(try h.d.writeRegs(hit.thread, &regs));

    const step = try h.runUntil(.{ .single_step_thread = hit.thread }, .single_step, null);
    try testing.expect(try h.d.readRegs(step.thread, &regs));
    try testing.expect(regs.rip != entry and regs.rip <= std.math.maxInt(u32));
    try testing.expectEqual(@as(u64, 0), regs.rflags & arch.x64.RFlag.trap);

    const watched = [_]demon.Trap{.{ .process = h.process, .vaddr = regs.rsp - 4, .id = 12, .flags = demon.TrapFlags.break_on_write, .size = 4 }};
    const write = try h.runUntil(.{ .traps = &watched }, .breakpoint, null);
    try testing.expectEqual(@as(u64, 12), write.user_data);
    try testing.expect(try h.d.readRegs(write.thread, &regs));
    for ([_]u64{ regs.dr0, regs.dr7, regs.dr6 & 0xf }) |v| try testing.expectEqual(@as(u64, 0), v);
    try testing.expect(h.d.kill(h.process, 9));
    try testing.expectEqual(@as(u32, 9), (try h.runUntil(.{}, .exit_process, null)).code);
}

fn halt(h: *Harness, ok: *bool) void {
    ok.* = h.d.halt(0, 0);
}

test "demon: a 32-bit program halted goes on after" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try launch(&h, "loop");
    _ = try h.runUntil(.{}, .handshake_complete, null);
    for (0..2) |_| {
        var ok = false;
        const t = try std.Thread.spawn(.{}, halt, .{ &h, &ok });
        t.join();
        try testing.expect(ok);
        _ = try h.runUntil(.{}, .halt, null);
        var regs: arch.x64.RegBlock = .{};
        try testing.expect(try h.d.readRegs(h.main_thread, &regs));
        try testing.expect(regs.rip != 0 and regs.rip <= std.math.maxInt(u32));
    }
    try testing.expectEqual(@as(u32, 3), (try h.runUntil(.{}, .exit_process, null)).code);
}
