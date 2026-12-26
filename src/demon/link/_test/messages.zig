const std = @import("std");
const codec = @import("../codec.zig");
const demon = @import("../../__root__.zig");
const handshake = @import("../handshake.zig");
const m = @import("../messages.zig");

const testing = std.testing;

const launch: m.Launch = .{
    .cmd_line = &.{ "D:/a/b.exe", "one", "" },
    .path = "D:/a",
    .env = &.{"A=1"},
    .inherit_env = false,
    .debug_subprocesses = true,
    .no_window = true,
    .stdin_path = "D:/in.txt",
    .capture_output = true,
};

const ctrls: demon.RunCtrls = .{
    .priority_thread = .{ .index = 1, .gen = 2 },
    .single_step_thread = .{ .index = 3, .gen = 4 },
    .run_entities = &.{ .{ .index = 5, .gen = 6 }, .{ .index = 7, .gen = 8 } },
    .traps = &.{.{ .process = .{ .index = 9, .gen = 10 }, .vaddr = 0x1_4000_1000, .id = 11, .flags = 12, .size = 13 }},
    .ignore_previous_exception = true,
    .run_entities_are_processes = true,
    .time_limit_ms = 14,
};

const module: demon.ModuleInfo = .{
    .arch = .x64,
    .vsize = 1,
    .entry_point_voff = 2,
    .module_path = "D:/a/b.exe",
    .debug_info_path = "b.pdb",
    .debug_info_guid = @splat(3),
    .debug_info_timestamp = 4,
    .debug_info_age = 5,
    .tls_index = 6,
    .tls_offset = 7,
    .pe_intel_pdatas_vaddr_range = .{ .min = 8, .max = 9 },
    .eh_frame_header_vaddr_range = .{ .min = 10, .max = 11 },
    .raddbg_info_voff_range = .{ .min = 12, .max = 13 },
    .raddbg_is_attached_marker_voff = 14,
};

const events = [_]demon.Event{
    .{ .kind = .load_module, .process = .{ .index = 1, .gen = 2 }, .module = .{ .index = 3, .gen = 4 }, .arch = .x64, .address = 5, .size = 6, .string = "b.exe", .module_info = &module },
    .{
        .kind = .exception,
        .error_kind = .invalid_handle,
        .memory_kind = .commit,
        .exception_kind = .memory_write,
        .thread = .{ .index = 7, .gen = 8 },
        .code = 0xc0000005,
        .flags = 9,
        .instruction_pointer = 10,
        .stack_pointer = 11,
        .user_data = 12,
        .exception_repeated = true,
        .exception_params = .{ 13, 14, 15, 16 },
        .exception_param_count = 2,
        .tls_root_vaddr = 17,
    },
};

/// Each kind of body that is more than a few numbers.
fn bodies(arena: std.mem.Allocator) ![4][]const u8 {
    var w: [4]codec.Writer = @splat(.{ .gpa = arena });
    try m.putLaunch(&w[0], launch);
    try m.putRunCtrls(&w[1], ctrls);
    try m.putEvents(&w[2], &events);
    var regs: m.ThreadRegs = .{ .thread = .{ .index = 1, .gen = 2 }, .block = .{ .rip = 0x1234 } };
    regs.block.zmm[31].u64[7] = 5;
    try m.putThreadRegs(&w[2], &regs);
    try m.putProcesses(&w[3], &.{ .{ .name = "a.exe", .pid = 4 }, .{ .name = "", .pid = 8 } });
    return .{ w[0].list.items, w[1].list.items, w[2].list.items, w[3].list.items };
}

/// Reads `body` as the body `i` of `bodies`.
fn read(arena: std.mem.Allocator, i: usize, body: []const u8) !void {
    var r: codec.Reader = .{ .bytes = body };
    switch (i) {
        0 => _ = try m.getLaunch(&r, arena),
        1 => _ = try m.getRunCtrls(&r, arena),
        2 => {
            _ = try m.getEvents(&r, arena);
            _ = try m.getThreadRegs(&r);
        },
        else => _ = try m.getProcesses(&r, arena),
    }
    try r.end();
}

test "demon link: messages are read as they were written" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const b = try bodies(arena);
    var r: codec.Reader = .{ .bytes = b[0] };
    try testing.expectEqualDeep(launch, try m.getLaunch(&r, arena));
    r = .{ .bytes = b[1] };
    try testing.expectEqualDeep(ctrls, try m.getRunCtrls(&r, arena));
    r = .{ .bytes = b[2] };
    try testing.expectEqualDeep(@as([]const demon.Event, &events), try m.getEvents(&r, arena));
    const regs = try m.getThreadRegs(&r) orelse return error.NoRegisters;
    try testing.expectEqual(0x1234, regs.block.rip);
    try testing.expectEqual(5, regs.block.zmm[31].u64[7]);
    try r.end();
    r = .{ .bytes = b[3] };
    const list = try m.getProcesses(&r, arena);
    try testing.expectEqualStrings("a.exe", list[0].name);
    try testing.expectEqual(8, list[1].pid);
}

test "demon link: what is cut short, too long or wrong is an error" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    for (0..4) |i| {
        _ = state.reset(.retain_capacity);
        const body = (try bodies(state.allocator()))[i];
        for (0..body.len) |n| try testing.expectError(error.BadMessage, read(state.allocator(), i, body[0..n]));
        try testing.expectError(error.BadMessage, read(state.allocator(), i, try std.mem.concat(state.allocator(), u8, &.{ body, "x" })));
        // any byte changed is read or is an error, whatever it then says
        for (0..@min(body.len, 400)) |at| for ([_]u8{ 0x01, 0x80, 0xff }) |x| {
            const bad = try state.allocator().dupe(u8, body);
            bad[at] ^= x;
            read(state.allocator(), i, bad) catch |err| try testing.expectEqual(error.BadMessage, err);
        };
    }
    // and what was never a message
    var prng: std.Random.DefaultPrng = .init(766);
    for (0..4000) |n| {
        _ = state.reset(.retain_capacity);
        const noise = try state.allocator().alloc(u8, n % 300);
        prng.random().bytes(noise);
        read(state.allocator(), n % 4, noise) catch |err| try testing.expectEqual(error.BadMessage, err);
    }
    // a count without its items is refused before room is made for them
    var none: [4]u8 = @splat(0xff);
    try testing.expectError(error.BadMessage, read(testing.failing_allocator, 3, &none));
}

test "demon link: the messages are those of the protocol's number" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var sha: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (try bodies(state.allocator())) |b| sha.update(b);
    for (@typeInfo(m.Kind).@"enum".field_names) |name| sha.update(name);
    // where this fails the messages have changed: raise `handshake.protocol`,
    // then take the new value
    try testing.expectEqual(1, handshake.protocol);
    try testing.expectEqualStrings("b79f6b58c8432b08", &std.fmt.bytesToHex(sha.finalResult()[0..8].*, .lower));
}
