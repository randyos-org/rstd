//! x86 frames by rules over made-up memory, a function's end run to its
//! return, and the tables the rules come from.

const std = @import("std");
const unwind = @import("../__root__.zig");
const arch = @import("../../arch/__root__.zig");
const code = @import("../x86_code.zig");

const testing = std.testing;
const frames = unwind.x86_frames;
const Regs = arch.x64.RegBlock;
const Rule = frames.Rule;

const base = 0x40_0000;
const text_at = base + 0x1000;
const stack_at = 0x19_f000;
const caller_ip = text_at + 0x25;
const images = [_]unwind.Range{.{ .min = base, .max = base + 0x1_0000 }};

/// `call` before `caller_ip`; else what no function ends with.
const text = blk: {
    var t: [0x100]u8 = @splat(0xcc);
    t[0x20] = 0xe8;
    break :blk t;
};

const Memory = struct {
    map: unwind.MemoryMap = .{},
    stack: [0x100]u8 = @splat(0),
    text: [text.len]u8 = text,

    fn put(m: *Memory, off: usize, v: u32) void {
        std.mem.writeInt(u32, m.stack[off..][0..4], v, .little);
    }

    fn load(m: *Memory) !void {
        try m.map.push(testing.allocator, text_at, &m.text);
        try m.map.push(testing.allocator, stack_at, &m.stack);
    }
};

const Stepped = struct { r: unwind.StepResult, regs: Regs, cfa: u64 = 0 };

fn step(m: *const Memory, rule: ?Rule, start: Regs) Stepped {
    const row: frames.Row = .{ .voff = 0x1000, .rule = 1 };
    const table: frames.Table = if (rule) |*r| .{ .rows = std.mem.asBytes(&row), .rules = std.mem.asBytes(r) } else .{};
    var out: Stepped = .{ .r = .{}, .regs = start };
    const module: unwind.ModuleInfo = .{ .base_vaddr = base, .is_top = true, .frames = table, .images = &images };
    out.r = unwind.step(.pe_x86, .x86, &m.map, module, 0, out.regs.bytes(), &out.cfa);
    return out;
}

fn saved(cfa: frames.Cfa, reg: frames.Reg, offset: i32, places: []const struct { frames.Reg, i32, bool }) Rule {
    var r: Rule = .{ .cfa = cfa, .reg = reg, .offset = offset };
    for (places) |p| if (frames.keptIndex(p[0])) |i| r.save(i, p[1], p[2]);
    return r;
}

test "unwind: an x86 frame without a frame pointer, its return address searched for" {
    var m: Memory = .{};
    defer m.map.deinit(testing.allocator);
    // an address in the module that follows no call, two saved registers,
    // the return address
    m.put(0x10, text_at + 0x40);
    m.put(0x14, 0x51);
    m.put(0x18, 0xb0);
    m.put(0x1c, caller_ip);
    try m.load();
    const rule = saved(.search, .esp, 8, &.{ .{ .ebx, -8, false }, .{ .esi, -12, false } });
    const s = step(&m, rule, .{ .rip = text_at + 0x50, .rsp = stack_at, .rbp = 0x77, .rdi = 0xd1 });
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(stack_at + 0x20, s.regs.rsp);
    try testing.expectEqual(s.regs.rsp, s.cfa);
    try testing.expectEqual(0xb0, s.regs.rbx);
    try testing.expectEqual(0x51, s.regs.rsi);
    try testing.expectEqual(0x77, s.regs.rbp);
    try testing.expectEqual(0xd1, s.regs.rdi);
}

test "unwind: an x86 frame at a register, and at an address in memory" {
    var m: Memory = .{};
    defer m.map.deinit(testing.allocator);
    m.put(0x40, 0x66);
    m.put(0x44, caller_ip);
    // the CFA itself, and the caller's `ebp` beside it
    m.put(0x2c, stack_at + 0x48);
    m.put(0x30, 0xbb);
    try m.load();
    const at: Regs = .{ .rip = text_at + 0x50, .rsp = stack_at + 0x10, .rbp = stack_at + 0x40 };
    var s = step(&m, saved(.register, .ebp, 8, &.{.{ .ebp, -8, false }}), at);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(0x66, s.regs.rbp);
    try testing.expectEqual(stack_at + 0x48, s.cfa);

    var aligned = at;
    aligned.rbp = stack_at + 0x30;
    s = step(&m, saved(.memory, .ebp, -4, &.{.{ .ebp, 0, true }}), aligned);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(0xbb, s.regs.rbp);
    try testing.expectEqual(stack_at + 0x48, s.cfa);
}

test "unwind: an x86 rule that leads nowhere gives way to the frame pointer" {
    var m: Memory = .{};
    defer m.map.deinit(testing.allocator);
    m.put(0x40, 0x66);
    m.put(0x44, 0x1234);
    try m.load();
    const at: Regs = .{ .rip = text_at + 0x50, .rsp = stack_at, .rbp = stack_at + 0x40 };
    const rule: Rule = .{ .cfa = .search };
    var s = step(&m, rule, at);
    // the stack is searched to its end, which is asked for once
    try testing.expectEqual(unwind.StepStatus.failed_memory_read, s.r.status);
    try testing.expectEqual(stack_at + 0x100, s.r.missed_read.min);
    try testing.expect(try m.map.markAbsent(testing.allocator, s.r.missed_read));
    try testing.expect(!try m.map.markAbsent(testing.allocator, s.r.missed_read));
    s = step(&m, rule, at);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(0x1234, s.regs.rip);
    try testing.expectEqual(0x66, s.regs.rbp);
}

test "unwind: a call to where there is no memory" {
    var m: Memory = .{};
    defer m.map.deinit(testing.allocator);
    m.put(0, caller_ip);
    try m.load();
    var s = step(&m, null, .{ .rip = 0x1000, .rsp = stack_at, .rbp = 0x55 });
    while (s.r.status == .failed_memory_read) {
        try testing.expect(try m.map.markAbsent(testing.allocator, s.r.missed_read));
        s = step(&m, null, .{ .rip = 0x1000, .rsp = stack_at, .rbp = 0x55 });
    }
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(0x55, s.regs.rbp);
}

test "unwind: an x86 function's end run to its return" {
    const start: code.Regs = .{ 1, stack_at + 0x18, 3, 4, stack_at, stack_at + 0x14, 7, 8 };
    // where the return address is, and `ebp` after it
    const Case = struct { []const u8, u32, u32 };
    for ([_]Case{
        .{ "\x83\xc4\x10\x5e\x5b\xc3", 0x18, stack_at + 0x14 }, // add esp, 16; pop esi; pop ebx; ret
        .{ "\x81\xc4\x20\x00\x00\x00\xc2\x08\x00", 0x20, stack_at + 0x14 }, // add esp, 32; ret 8
        .{ "\x8b\xc6\xc9\xc3", 0x18, 0x1005 }, // mov eax, esi; leave; ret
        .{ "\x89\xec\x5d\xf3\xc3", 0x18, 0x1005 }, // mov esp, ebp; pop ebp; rep ret
        .{ "\x8d\x65\xfc\x5b\x5d\xc3", 0x18, 0x1005 }, // lea esp, [ebp-4]; pop ebx; pop ebp; ret
        .{ "\x8d\x64\x24\x08\x31\xc0\xc5\xf8\x77\xc3", 8, stack_at + 0x14 }, // lea esp, [esp+8]; xor eax, eax
    }) |c| {
        var m: Memory = .{};
        defer m.map.deinit(testing.allocator);
        for (0..0x40) |i| m.put(i * 4, 0x1000 + @as(u32, @intCast(i)));
        @memcpy(m.text[0..c[0].len], c[0]);
        try m.load();
        const to = switch (code.runToReturn(&m.map, text_at, start)) {
            .returned => |t| t,
            else => return error.NoReturn,
        };
        try testing.expectEqual(0x1000 + c[1] / 4, to.ip);
        try testing.expectEqual(stack_at + c[1] + 4, to.regs[4]);
        try testing.expectEqual(c[2], to.regs[5]);
    }
    for ([_][]const u8{ "\x55\x8b\xec", "\x83\xec\x10\xc3", "\x8d\x45\xfc\xc3", "\x5b\xeb\x02", "\x33\xc1\xc3" }) |c| {
        var m: Memory = .{};
        defer m.map.deinit(testing.allocator);
        @memcpy(m.text[0..c.len], c);
        try m.load();
        try testing.expectEqual(code.Result.not_an_end, code.runToReturn(&m.map, text_at, start));
    }
}

test "unwind: the bytes before a return address" {
    for ([_]*const [7]u8{
        "\x90\x90\xe8\x01\x02\x03\x04", // call rel32
        "\x90\x90\x90\x90\x90\xff\xd0", // call eax
        "\x90\x90\x90\x90\xff\x55\x08", // call [ebp+8]
        "\x90\xff\x15\x01\x02\x03\x04", // call [address]
        "\x90\xff\x90\x01\x02\x03\x04", // call [eax+n]
        "\x90\x90\x90\xff\x54\x24\x08", // call [esp+8]
        "\xff\x14\x85\x01\x02\x03\x04", // call [eax*4+address]
        "\x90\x90\x90\x90\xff\x14\x24", // call [esp]
    }) |c| try testing.expect(code.followsCall(c));
    for ([_]*const [7]u8{ "\x90\x90\x90\x90\x90\xff\xe0", "\x90\x90\x90\x90\xff\xd0\x90", "\xcc\xcc\xcc\xcc\xcc\xcc\xcc" }) |c| try testing.expect(!code.followsCall(c));
}

test "unwind: x86 rows made of spans that overlap" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rule = struct {
        fn f(offset: i32) Rule {
            return .{ .cfa = .register, .offset = offset };
        }
    }.f;
    // a function's records run to its end; one that ends sooner gives way
    var spans = [_]frames.Span{
        .{ .first = 0x110, .opl = 0x140, .rule = rule(8) },
        .{ .first = 0x100, .opl = 0x140, .rule = rule(4) },
        .{ .first = 0x120, .opl = 0x130, .rule = rule(12) },
        .{ .first = 0x200, .opl = 0x210, .rule = rule(4) },
        .{ .first = 0x210, .opl = 0x220, .rule = rule(4) },
        .{ .first = 0x300, .opl = 0x300, .rule = rule(16) },
    };
    var b: frames.Builder = .{};
    try b.fill(a, &spans);
    const t = b.table();
    for ([_]struct { u64, ?i32 }{
        .{ 0, null },       .{ 0xff, null }, .{ 0x100, 4 },    .{ 0x10f, 4 }, .{ 0x110, 8 }, .{ 0x120, 12 },   .{ 0x12f, 12 },
        .{ 0x130, 8 },      .{ 0x13f, 8 },   .{ 0x140, null }, .{ 0x200, 4 }, .{ 0x21f, 4 }, .{ 0x220, null }, .{ 0x300, null },
        .{ 1 << 40, null },
    }) |x| try testing.expectEqual(x[1], if (t.find(x[0])) |r| r.offset else null);
    // equal rules are one, and a row that changes nothing is none
    try testing.expectEqual(3, t.ruleCount());
    try testing.expectEqual(7, t.rowCount());
}
