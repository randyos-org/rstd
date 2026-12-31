//! Tests: a dump written of a made-up process is read back the same, a
//! small one and one with all the memory.

const std = @import("std");
const minidump = @import("../__root__.zig");
const arch = @import("../../arch/__root__.zig");
const bytes = @import("../../bytes.zig");
const ranges = @import("../ranges.zig");

const testing = std.testing;
const Range = bytes.Range;
const Writer = minidump.Writer;
const Dump = minidump.Dump;

/// Memory in three pieces, a hole in one of which does not read.
const Memory = struct {
    const teb: Range = .{ .min = 0x9000, .max = 0xb000 };
    const stack: Range = .{ .min = 0x20000, .max = 0x24000 };
    const image: Range = .{ .min = 0x1_4000_0000, .max = 0x1_4000_4000 };
    const all = [_]Range{ .{ .min = 0x9000, .max = 0xa000 }, .{ .min = 0xa000, .max = 0xb000 }, stack, image };
    const hole: Range = .{ .min = image.min + 0x1800, .max = image.min + 0x1900 };

    /// What is written on top of each byte being its address's low half.
    words: []const struct { u64, u64 },

    fn byte(m: *const Memory, vaddr: u64) u8 {
        for (m.words) |w| if (vaddr -% w[0] < 8) return @truncate(w[1] >> @intCast(8 * (vaddr - w[0])));
        return @truncate(vaddr);
    }

    fn read(ctx: *anyopaque, vaddr: u64, dst: []u8) error{SourceGone}!u64 {
        const m: *const Memory = @ptrCast(@alignCast(ctx));
        for (dst, 0..) |*d, i| {
            const at = vaddr +| i;
            if (ranges.containing(&all, at) == null or hole.contains(at)) return i;
            d.* = m.byte(at);
        }
        return dst.len;
    }

    fn gone(_: *anyopaque, _: u64, _: []u8) error{SourceGone}!u64 {
        return error.SourceGone;
    }

    fn nextReadable(_: *anyopaque, vaddr: u64) ?Range {
        for (all) |r| if (vaddr < r.max) return .{ .min = @max(r.min, vaddr), .max = r.max };
        return null;
    }
};

test "minidump: one written says what it was given, and has the memory" {
    const gpa = testing.allocator;
    var regs: arch.x64.RegBlock = .{ .rip = Memory.image.min + 0x40, .rsp = 0x21000, .rflags = 0x202 };
    for (&regs.zmm, 0..) |*z, n| @memset(&z.u8, @intCast(n + 1));
    for (&regs.k, 0..) |*k, n| k.* = n;
    // the stack ends where the thread's block says, and points into the image
    var memory: Memory = .{ .words = &.{ .{ Memory.teb.min + 8, 0x23000 }, .{ 0x21008, Memory.image.min + 0x2800 } } };
    const guid: [16]u8 = @splat(7);
    const process: Writer.Process = .{
        .id = 77,
        .time = 9,
        .threads = &.{ .{ .id = 11, .name = "worker", .teb = Memory.teb.min, .regs = regs }, .{ .id = 12, .regs = .{} } },
        .modules = &.{ .{ .range = Memory.image, .path = "C:/made/up.exe", .pdb_name = "up.pdb", .pdb_guid = guid, .pdb_age = 3 }, .{ .range = .{ .min = 0x5000, .max = 0x6000 }, .path = "gone.dll" } },
        .exception = .{ .thread_id = 11, .code = 0xc0000005, .address = regs.rip, .parameters = &.{ 0, 16 } },
    };
    for ([_]bool{ false, true }) |full| {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try Writer.write(gpa, &out.writer, .{ .ctx = &memory, .read = Memory.read, .nextReadable = Memory.nextReadable }, process, full);
        var d: Dump = try .init(gpa, out.written());
        defer d.deinit(gpa);

        try testing.expectEqual(arch.Arch.x64, d.arch());
        try testing.expectEqual(9, d.header.time_date_stamp);
        try testing.expectEqual(2, d.threads.len);
        const t = d.threadById(11) orelse return error.NoThread;
        try testing.expectEqualStrings("worker", t.name);
        try testing.expectEqual(Memory.teb.min, t.teb);
        try testing.expectEqual(Range{ .min = 0x21000, .max = 0x23000 }, t.stack);
        const got = d.threadRegisters(t) orelse return error.NoRegisters;
        try testing.expectEqualSlices(u8, std.mem.asBytes(&regs.zmm), std.mem.asBytes(&got.zmm));
        try testing.expectEqualSlices(u64, &regs.k, &got.k);
        try testing.expectEqual(regs.rip, got.rip);
        try testing.expectEqual(2, d.modules.len);
        try testing.expectEqual(Memory.image, d.modules[0].range);
        try testing.expectEqualStrings("C:/made/up.exe", d.modules[0].path);
        try testing.expectEqualStrings("up.pdb", d.modules[0].codeview.path);
        try testing.expectEqual(3, d.modules[0].codeview.age);
        try testing.expectEqualSlices(u8, &guid, std.mem.asBytes(&d.modules[0].codeview.guid));
        try testing.expectEqual(0, d.modules[1].codeview.magic);
        const e = d.exception orelse return error.NoException;
        try testing.expectEqual(0xc0000005, e.code);
        try testing.expectEqualSlices(u64, &.{ 0, 16 }, e.params());

        // the memory: the stack in use, the block, what is pointed to
        for ([_]u64{ Memory.teb.min, 0x21000, 0x22ff0, regs.rip, Memory.image.min + 0x2800 }) |at| {
            var b: [16]u8 = undefined;
            try testing.expectEqual(16, d.read(at, &b));
            for (b, 0..) |x, k| try testing.expectEqual(memory.byte(at + k), x);
        }
        var b: [1]u8 = undefined;
        try testing.expectEqual(@intFromBool(full), d.read(0x20000, &b));
        // what no longer read is zeros
        if (full) {
            try testing.expectEqual(1, d.read(Memory.hole.min, &b));
            try testing.expectEqual(0, b[0]);
            try testing.expectEqual(1, d.read(Memory.image.min + 0x2041, &b));
            try testing.expectEqual(0x41, b[0]);
            try testing.expectEqual(ranges.size(&Memory.all), blk: {
                var n: u64 = 0;
                for (d.memory) |m| n += m.vaddr.len();
                break :blk n;
            });
        }
    }
    var none: Memory = .{ .words = &.{} };
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try testing.expectError(error.SourceGone, Writer.write(gpa, &out.writer, .{ .ctx = &none, .read = Memory.gone, .nextReadable = Memory.nextReadable }, process, true));
}

test "minidump: ranges are cut to those there and joined" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const in = [_]Range{ .{ .min = 10, .max = 20 }, .{ .min = 30, .max = 40 }, .{ .min = 40, .max = 50 } };
    var list = [_]Range{ .{ .min = 35, .max = 60 }, .{ .min = 0, .max = 12 }, .{ .min = 11, .max = 13 }, .{ .min = 15, .max = 32 }, .{ .min = 21, .max = 22 } };
    const got = try ranges.within(arena.allocator(), &list, &in);
    try testing.expectEqualSlices(Range, &.{ .{ .min = 10, .max = 13 }, .{ .min = 15, .max = 20 }, .{ .min = 30, .max = 32 }, .{ .min = 35, .max = 50 } }, got);
    try testing.expectEqual(null, ranges.containing(&in, 20));
    try testing.expectEqual(in[1], ranges.containing(&in, 39));
    try testing.expectEqual(null, ranges.containing(&in, 50));
}
