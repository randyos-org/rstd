//! Tests: kernel dumps written by `Writer` in each form with physical memory
//! read back, and files that are cut short or say what is not so.

const std = @import("std");
const kd = @import("../__root__.zig");
const arch = @import("../../arch/__root__.zig");
const pe_format = @import("../../pe/format.zig");

const testing = std.testing;
const gpa = testing.allocator;
const Dump = kd.Dump;
const Writer = kd.Writer;
const page = kd.format.page_size;

const data_vaddr: u64 = 0xffff_a000_0000_0ff0;
const text = "what a machine had in its memory";

const Made = struct {
    arena: std.heap.ArenaAllocator,
    w: Writer,

    fn init(m: *Made, levels: u3) !void {
        m.arena = .init(gpa);
        errdefer m.arena.deinit();
        m.w = try .init(m.arena.allocator(), levels);
        m.w.header.bug_check_code = 0xd1;
        m.w.header.bug_check_parameters = .{ 1, 2, 0, 0xffff_f801_2345_6789 };
        try m.w.put(data_vaddr, text);
        const contexts = [_][arch.x64.wincontext.size]u8{ Writer.contextAt(0xffff_f800_0100_1234, 0xffff_8000_0000_5f00), Writer.contextAt(0xffff_f800_0100_4321, 0xffff_8000_0001_5e00) };
        try m.w.machine(&.{
            .{ .base = 0xffff_f800_0100_0000, .size = 0x9000, .path = "\\SystemRoot\\system32\\ntoskrnl.exe", .time_date_stamp = 0x1234, .checksum = 5 },
            .{ .base = 0xffff_f800_0200_0000, .size = 0x3000, .path = "\\??\\C:\\made\\up.sys", .time_date_stamp = 6 },
        }, &.{
            .{ .context = &contexts[0], .stack = .{ .min = 0xffff_8000_0000_0000, .max = 0xffff_8000_0000_6000 } },
            .{ .context = &contexts[1], .stack = .{ .min = 0xffff_8000_0001_0000, .max = 0xffff_8000_0001_6000 } },
        });
    }
};

fn expectMemory(d: *const Dump, vaddr: u64, want: []const u8) !void {
    var got: [64]u8 = undefined;
    try testing.expectEqual(want.len, d.space.read(vaddr, got[0..want.len]));
    try testing.expectEqualStrings(want, got[0..want.len]);
}

test "kerneldump: each form has the memory, the modules, the processors and the bug check" {
    for ([_]u3{ 4, 5 }) |levels| for (std.enums.values(Writer.Form)) |form| {
        var m: Made = undefined;
        try m.init(levels);
        defer m.arena.deinit();
        const file = try m.w.finish(form);
        try testing.expect(Dump.is(file));
        var d: Dump = try .init(gpa, file);
        defer d.deinit(gpa);
        try expectMemory(&d, data_vaddr, text);
        try expectMemory(&d, data_vaddr + 16, text[16..]);

        try testing.expectEqual(2, d.modules.len);
        try testing.expectEqualStrings("\\SystemRoot\\system32\\ntoskrnl.exe", d.modules[0].path);
        try testing.expectEqual(0xffff_f800_0100_0000, d.modules[0].range.min);
        try testing.expectEqual(0x9000, d.modules[0].range.len());
        try testing.expectEqual(0x1234, d.modules[0].time_date_stamp);
        try testing.expectEqual(5, d.modules[0].checksum);
        try testing.expectEqual(0, d.modules[0].codeview.magic);
        try testing.expectEqualStrings("\\??\\C:\\made\\up.sys", d.modules[1].path);

        try testing.expectEqual(2, d.processors.len);
        try testing.expectEqual(0, d.stopped);
        try testing.expectEqual(1, d.processors[1].number.?);
        try testing.expectEqual(0xffff_f800_0100_4321, Dump.registers(&d.processors[1]).?.rip);
        try testing.expectEqual(0xffff_8000_0001_6000, d.processors[1].stack.max);
        try testing.expect(d.processors[1].thread != 0);

        try testing.expectEqual(0xd1, d.bug_check.code);
        try testing.expectEqual(0xffff_f801_2345_6789, d.bug_check.parameters[3]);
        try testing.expect(!d.isLive());
    };
}

test "kerneldump: the processor of the bug check is told by its registers, then by its stack, else is one of its own" {
    var m: Made = undefined;
    try m.init(4);
    defer m.arena.deinit();
    for ([_]struct { rsp: u64, stopped: usize, count: usize }{
        .{ .rsp = 0xffff_8000_0001_5e00, .stopped = 1, .count = 2 },
        .{ .rsp = 0xffff_8000_0001_0100, .stopped = 1, .count = 2 },
        .{ .rsp = 0xffff_8000_0002_0000, .stopped = 2, .count = 3 },
    }) |want| {
        const context = Writer.contextAt(0xffff_f800_0100_4321, want.rsp);
        @memcpy(m.w.header.context_record[0..context.len], &context);
        var d: Dump = try .init(gpa, try m.w.finish(.bitmap));
        defer d.deinit(gpa);
        try testing.expectEqual(want.count, d.processors.len);
        try testing.expectEqual(want.stopped, d.stopped);
        // the header's registers are the ones of the bug check
        try testing.expectEqual(want.rsp, Dump.registers(&d.processors[d.stopped]).?.rsp);
        try testing.expectEqual(want.count == 3, d.processors[d.stopped].number == null);
    }
}

test "kerneldump: large pages, pages in transition, and what is not mapped or not in the dump" {
    var m: Made = undefined;
    try m.init(4);
    defer m.arena.deinit();
    const w = &m.w;
    const base: u64 = 0xffff_b000_0000_0000;
    // 2 MiB at a physical address of its own, of which the dump has a page
    std.mem.writeInt(u64, try w.entry(base, 2), 0x4000_0000 | 0x83, .little);
    const part = try w.arena.create([page]u8);
    part.* = @splat(0x22);
    try w.pages.put(w.arena, 0x4000_0000 / page + 7, part);
    // 1 GiB
    std.mem.writeInt(u64, try w.entry(base + (1 << 30), 3), 0x8000_0000 | 0x83, .little);
    const far = try w.arena.create([page]u8);
    far.* = @splat(0x11);
    try w.pages.put(w.arena, 0x8000_0000 / page + 0x12345, far);
    // a page in transition, one of a prototype, one in the page file
    const moved = base + (2 << 30);
    try w.put(moved, "moved");
    const at = try w.entry(moved, 1);
    const pfn = std.mem.readInt(u64, at, .little) & ~@as(u64, 0xfff);
    std.mem.writeInt(u64, at, pfn | 0x800, .little);
    std.mem.writeInt(u64, try w.entry(moved + page, 1), pfn | 0xc00, .little);
    std.mem.writeInt(u64, try w.entry(moved + 2 * page, 1), pfn | 0x80, .little);

    var d: Dump = try .init(gpa, try w.finish(.ranges));
    defer d.deinit(gpa);
    var got: [2 * page]u8 = undefined;
    try testing.expectEqual(0, d.space.read(base, &got));
    try testing.expectEqual(page - 5, d.space.read(base + 7 * page + 5, &got));
    try testing.expectEqual(0x22, got[0]);
    try testing.expectEqual(16, d.space.read(base + (1 << 30) + 0x12345 * page + 100, got[0..16]));
    try testing.expectEqual(0x11, got[0]);
    try expectMemory(&d, moved, "moved");
    try testing.expectEqual(0, d.space.read(moved + page, got[0..1]));
    try testing.expectEqual(0, d.space.read(moved + 2 * page, got[0..1]));
    // no address, and past the last one
    try testing.expectEqual(0, d.space.read(0x1234_0000_0000_0000, got[0..1]));
    try testing.expectEqual(0, d.space.read(std.math.maxInt(u64), &got));

    // one piece after the other, in order and as far as the last
    const first = d.space.nextRange(0).?;
    try testing.expectEqual(0xffff_a000_0000_0000, first.min);
    try testing.expectEqual(0xffff_a000_0000_2000, first.max);
    try testing.expectEqual(data_vaddr, d.space.nextRange(data_vaddr).?.min);
    const second = d.space.nextRange(first.max).?;
    try testing.expectEqual(base + 7 * page, second.min);
    try testing.expectEqual(base + 8 * page, second.max);
    try testing.expectEqual(base + (1 << 30) + 0x12345 * page, d.space.nextRange(second.max).?.min);
    try testing.expectEqual(null, d.space.nextRange(w.next_vaddr));
}

test "kerneldump: a module names its PDB in its headers" {
    var m: Made = undefined;
    try m.init(4);
    defer m.arena.deinit();
    const base: u64 = 0xffff_f800_0100_0000;
    var image: [0x600]u8 = @splat(0);
    image[0..2].* = "MZ".*;
    std.mem.writeInt(u32, image[0x3c..0x40], 0x80, .little);
    image[0x80..0x84].* = "PE\x00\x00".*;
    std.mem.writeInt(u16, image[0x84..0x86], 0x8664, .little);
    std.mem.writeInt(u16, image[0x94..0x96], 240, .little);
    std.mem.writeInt(u16, image[0x98..0x9a], 0x20b, .little);
    std.mem.writeInt(u32, image[0x98 + 108 ..][0..4], 16, .little);
    const dir = 0x98 + 112 + 8 * 6;
    std.mem.writeInt(u32, image[dir..][0..4], 0x400, .little);
    std.mem.writeInt(u32, image[dir + 4 ..][0..4], 28, .little);
    std.mem.writeInt(u32, image[0x400 + 12 ..][0..4], 2, .little);
    std.mem.writeInt(u32, image[0x400 + 16 ..][0..4], 64, .little);
    std.mem.writeInt(u32, image[0x400 + 20 ..][0..4], 0x500, .little);
    const cv: pe_format.CvHeaderPdb70 = .{ .magic = pe_format.codeview_pdb70_magic, .guid = std.mem.bytesToValue(pe_format.Guid, &@as([16]u8, @splat(9))), .age = 1 };
    @memcpy(image[0x500..][0..@sizeOf(pe_format.CvHeaderPdb70)], std.mem.asBytes(&cv));
    @memcpy(image[0x500 + @sizeOf(pe_format.CvHeaderPdb70) ..][0..12], "ntkrnlmp.pdb");
    try m.w.put(base, &image);
    var d: Dump = try .init(gpa, try m.w.finish(.runs));
    defer d.deinit(gpa);
    try testing.expectEqualStrings("ntkrnlmp.pdb", d.modules[0].codeview.path);
    try testing.expectEqual(1, d.modules[0].codeview.age);
    try testing.expect(d.modules[0].codeview.guid.eql(cv.guid));
    try testing.expectEqual(0, d.modules[1].codeview.magic);
}

test "kerneldump: without the kernel's table there is one processor, and a list that goes round ends" {
    var m: Made = undefined;
    try m.init(4);
    defer m.arena.deinit();
    m.w.header.kd_debugger_data_block = kd.format.unwritten;
    // the second module's entry names itself the next
    var head: [8]u8 = undefined;
    {
        var d: Dump = try .init(gpa, try m.w.finish(.bitmap));
        defer d.deinit(gpa);
        try testing.expectEqual(2, d.modules.len);
        try testing.expectEqual(1, d.processors.len);
        try testing.expectEqual(null, d.processors[0].number);
        try testing.expectEqual(0xffff_f800_0100_1234, Dump.registers(&d.processors[0]).?.rip);
        const first = d.space.value(u64, m.w.header.ps_loaded_module_list).?;
        const second = d.space.value(u64, first).?;
        std.mem.writeInt(u64, &head, second, .little);
        try m.w.put(second, &head);
    }
    var d: Dump = try .init(gpa, try m.w.finish(.bitmap));
    defer d.deinit(gpa);
    try testing.expectEqual(4096, d.modules.len);
}

test "kerneldump: what cannot be read is an error" {
    var m: Made = undefined;
    try m.init(4);
    defer m.arena.deinit();
    const h = &m.w.header;
    try testing.expectError(error.NotAKernelDump, Dump.init(gpa, "MDMP and more"));
    try testing.expectError(error.NotAKernelDump, Dump.init(gpa, "PAGE"));
    try testing.expectError(error.UnsupportedMachine, Dump.init(gpa, "PAGEDUMP"));
    try testing.expectError(error.TruncatedHeader, Dump.init(gpa, "PAGEDU64"));
    h.machine_image_type = 0xaa64;
    try testing.expectError(error.UnsupportedMachine, Dump.init(gpa, try m.w.finish(.bitmap)));
    h.machine_image_type = kd.format.machine_x64;
    h.attributes.encrypted_dump_data = true;
    try testing.expectError(error.Encrypted, Dump.init(gpa, try m.w.finish(.bitmap)));
    h.attributes = .{};
    const file = try m.w.finish(.bitmap);
    const kind: *align(1) u32 = std.mem.bytesAsValue(u32, file[0xf98..][0..4]);
    kind.* = 2;
    try testing.expectError(error.UnsupportedKind, Dump.init(gpa, file));
    kind.* = 77;
    try testing.expectError(error.UnsupportedKind, Dump.init(gpa, file));
    for ([_]u32{ 1, 8 }) |k| {
        kind.* = k;
        try testing.expectError(error.BadPageList, Dump.init(gpa, file));
    }
}

test "kerneldump: a file cut anywhere, or with any of its bytes changed, is read or refused" {
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    for (std.enums.values(Writer.Form)) |form| {
        var m: Made = undefined;
        try m.init(4);
        defer m.arena.deinit();
        const whole = try m.w.finish(form);
        const file = try gpa.alloc(u8, whole.len);
        defer gpa.free(file);
        for (0..200) |_| {
            @memcpy(file, whole);
            const end = if (r.boolean()) file.len else r.uintLessThan(usize, file.len + 1);
            for (0..r.uintLessThan(usize, 40)) |_| {
                // mostly where the structures are
                const at = if (r.boolean()) r.uintLessThan(usize, file.len) else 0x2000 + r.uintLessThan(usize, 0x100);
                file[at] = r.int(u8);
            }
            var d = Dump.init(gpa, file[0..end]) catch continue;
            defer d.deinit(gpa);
            var got: [64]u8 = undefined;
            _ = d.space.read(data_vaddr, &got);
        }
    }
}
