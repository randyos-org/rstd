//! Tests: a minidump written of the tests' own stopped program
//! (`debuggee.zig`) says what the demon does of it.

const std = @import("std");
const minidump = @import("../../../../minidump/__root__.zig");
const arch = @import("../../../../arch/__root__.zig");
const debuggee = @import("rstd_demon_debuggee");
const Demon = @import("../Demon.zig");
const Harness = @import("demon.zig").Harness;

const testing = std.testing;
const gpa = testing.allocator;
const Dump = minidump.Dump;

fn written(h: *Harness, dir: std.Io.Dir, name: []const u8, options: Demon.DumpOptions) ![]u8 {
    {
        const file = try dir.createFile(testing.io, name, .{});
        defer file.close(testing.io);
        try h.d.writeDump(h.process, file.handle, options);
    }
    return dir.readFileAlloc(testing.io, name, gpa, .limited(1 << 30));
}

test "demon: a dump of a stopped program has its threads, modules and memory" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.launch("poke");
    const said = try h.runUntil(.{}, .debug_string, null);
    const vaddr = try std.fmt.parseInt(u64, said.string["rstd-demon-poke ".len..], 16);
    var v: u32 = 0x1234_5678;
    try testing.expect(h.d.write(h.process, vaddr, std.mem.asBytes(&v)));
    var regs: arch.x64.RegBlock = .{};
    try testing.expect(try h.d.readRegs(h.main_thread, &regs));
    for (&regs.zmm, 0..) |*z, n| for (&z.u8, 0..) |*b, k| {
        b.* = @truncate(n * 64 + k * 3 + 1);
    };
    for (&regs.k, 1..) |*k, n| k.* = n;
    try testing.expect(try h.d.writeRegs(h.main_thread, &regs));
    // what this processor keeps of them
    try testing.expect(try h.d.readRegs(h.main_thread, &regs));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const small = try written(&h, tmp.dir, "small.dmp", .{});
    defer gpa.free(small);
    const full = try written(&h, tmp.dir, "full.dmp", .{ .full_memory = true, .thread = h.main_thread, .exception = .{ .code = 0xc0000005, .address = regs.rip, .parameters = &.{ 1, 0x10 } } });
    defer gpa.free(full);
    try testing.expect(small.len < full.len);

    for ([_][]const u8{ small, full }, 0..) |data, i| {
        var d: Dump = try .init(gpa, data);
        defer d.deinit(gpa);
        try testing.expectEqual(arch.Arch.x64, d.arch());
        v = 0;
        try testing.expectEqual(4, d.read(vaddr, std.mem.asBytes(&v)));
        try testing.expectEqual(0x1234_5678, v);
        var has_main = false;
        for (d.modules) |m| {
            if (std.ascii.endsWithIgnoreCase(m.path, "demon-debuggee.exe")) has_main = m.range.contains(vaddr) and m.codeview.magic != 0;
        }
        try testing.expect(has_main);
        var found = false;
        for (d.threads) |t| {
            const got = d.registers(t.context) orelse return error.NoRegisters;
            if (got.rsp != regs.rsp) continue;
            found = true;
            try testing.expectEqual(regs.rip, got.rip);
            try testing.expectEqual(regs.rbx, got.rbx);
            for (&regs.zmm, &got.zmm) |*want, *z| try testing.expectEqualSlices(u8, &want.u8, &z.u8);
            try testing.expectEqualSlices(u64, &regs.k, &got.k);
            var top: [8]u8 = undefined;
            var want: [8]u8 = undefined;
            try testing.expectEqual(8, d.read(regs.rsp, &top));
            try testing.expectEqual(8, h.d.read(h.process, regs.rsp, &want));
            try testing.expectEqualSlices(u8, &want, &top);
        }
        try testing.expect(found);
        if (i == 0) try testing.expectEqual(null, d.exception);
        if (d.exception) |e| {
            try testing.expectEqual(0xc0000005, e.code);
            try testing.expectEqual(regs.rip, e.address);
            try testing.expectEqualSlices(u64, &.{ 1, 0x10 }, e.params());
        } else try testing.expectEqual(0, i);
    }
}

test "demon: a dump of a 32-bit program has its registers, stack and thread block" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    _ = try h.d.launch(.{ .cmd_line = &.{ debuggee.path_x86, "loop" }, .path = "", .no_window = true, .job = h.job.handle });
    _ = try h.runUntil(.{}, .handshake_complete, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // at the loader's breakpoint, then waiting in Windows's code
    for (0..2) |round| {
        if (round == 1) {
            _ = try h.d.run(h.arena_state.allocator(), .{});
            try testing.expect(h.d.halt(0, 0));
            _ = try h.runUntil(.{}, .halt, null);
        }
        var regs: arch.x64.RegBlock = .{};
        try testing.expect(try h.d.readRegs(h.main_thread, &regs));
        const small = try written(&h, tmp.dir, "small.dmp", .{});
        defer gpa.free(small);
        const full = try written(&h, tmp.dir, "full.dmp", .{ .full_memory = true });
        defer gpa.free(full);
        for ([_][]const u8{ small, full }) |data| {
            var d: Dump = try .init(gpa, data);
            defer d.deinit(gpa);
            try testing.expectEqual(arch.Arch.x86, d.programArch());
            const t = for (d.threads) |*t| {
                const got = d.threadRegisters(t) orelse continue;
                if (got.rsp == regs.rsp) break t;
            } else return error.NoThread;
            const got = d.threadRegisters(t) orelse return error.NoThread;
            try testing.expectEqual(regs.rip, got.rip);
            try testing.expectEqual(regs.rbp, got.rbp);
            var want: [256]u8 = undefined;
            var stack: [256]u8 = undefined;
            try testing.expectEqual(256, h.d.read(h.process, regs.rsp, &want));
            try testing.expectEqual(256, d.read(regs.rsp, &stack));
            try testing.expectEqualSlices(u8, &want, &stack);
            try testing.expect(d.threadBlock(t) != 0);
        }
    }
}
