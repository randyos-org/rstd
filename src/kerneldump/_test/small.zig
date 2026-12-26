//! Tests: small kernel dumps written by `Writer` read back.

const std = @import("std");
const kd = @import("../__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;
const Dump = kd.Dump;
const Writer = kd.Writer;

const stack_vaddr: u64 = 0xffff_8000_0000_5000;
const thread_vaddr: u64 = 0xffff_a000_0000_1080;
const process_vaddr: u64 = 0xffff_a000_0000_2040;

fn made(w: *Writer) ![]u8 {
    w.header.bug_check_code = 0x161;
    const context = Writer.contextAt(0xffff_f800_0100_1234, stack_vaddr + 0x20);
    return w.finishSmall(.{
        .context = &context,
        .processor = 5,
        .stack = .{ .vaddr = stack_vaddr, .data = "the stack of the thread that was" },
        .modules = &.{
            .{ .base = 0xffff_f800_0100_0000, .size = 0x9000, .path = "\\SystemRoot\\system32\\ntoskrnl.exe", .time_date_stamp = 0x1234 },
            .{ .base = 0xffff_f800_0200_0000, .size = 0x3000, .path = "made up.sys", .time_date_stamp = 6 },
        },
        .blocks = &.{.{ .vaddr = 0xffff_f800_0100_1230, .data = "\x90\x90\xcc" }},
        .thread = thread_vaddr,
        .process = process_vaddr,
    });
}

test "kerneldump: a small dump has its stack, drivers, blocks, thread and process" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var w: Writer = try .init(arena.allocator(), 4);
    const file = try made(&w);
    var d: Dump = try .init(gpa, file);
    defer d.deinit(gpa);
    try testing.expectEqual(kd.format.Kind.triage, d.kind);
    try testing.expect(d.isLive());
    try testing.expectEqual(1, d.processors.len);
    const p = &d.processors[0];
    try testing.expectEqual(5, p.number.?);
    try testing.expectEqual(thread_vaddr, p.thread);
    try testing.expectEqual(0xffff_f800_0100_1234, Dump.registers(p).?.rip);
    try testing.expectEqual(stack_vaddr, p.stack.min);
    try testing.expectEqual(2, d.modules.len);
    try testing.expectEqualStrings("\\SystemRoot\\system32\\ntoskrnl.exe", d.modules[0].path);
    try testing.expectEqualStrings("made up.sys", d.modules[1].path);
    try testing.expectEqual(0x3000, d.modules[1].range.len());

    var got: [9]u8 = undefined;
    try testing.expectEqual(got.len, d.space.read(stack_vaddr, &got));
    try testing.expectEqualStrings("the stack", &got);
    try testing.expectEqual(3, d.space.read(0xffff_f800_0100_1230, &got));
    try testing.expectEqual(got.len, d.space.read(process_vaddr, &got));
    try testing.expectEqual(0x70, got[0]);
    try testing.expectEqual(process_vaddr, d.space.value(u64, thread_vaddr + 0x98).?);
    try testing.expectEqual(stack_vaddr, d.space.nextRange(0).?.min);
}

test "kerneldump: a small dump cut anywhere, or with any of its bytes changed, is read or refused" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var w: Writer = try .init(arena.allocator(), 4);
    const whole = try made(&w);
    try testing.expectError(error.TruncatedHeader, Dump.init(gpa, whole[0..0x2010]));
    const file = try gpa.alloc(u8, whole.len);
    defer gpa.free(file);
    var random: std.Random.DefaultPrng = .init(11);
    const r = random.random();
    for (0..2000) |_| {
        @memcpy(file, whole);
        const end = if (r.boolean()) file.len else r.uintLessThan(usize, file.len + 1);
        for (0..r.uintLessThan(usize, 20)) |_| file[0x2000 + r.uintLessThan(usize, file.len - 0x2000)] = r.int(u8);
        var d = Dump.init(gpa, file[0..end]) catch continue;
        defer d.deinit(gpa);
        var got: [64]u8 = undefined;
        _ = d.space.read(stack_vaddr, &got);
        _ = d.space.nextRange(0);
    }
}
