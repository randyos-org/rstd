//! Tests: minidumps written here, stream by stream, read back.

const std = @import("std");
const minidump = @import("../__root__.zig");
const arch = @import("../../arch/__root__.zig");
const pe_format = @import("../../pe/format.zig");

const testing = std.testing;
const gpa = testing.allocator;
const format = minidump.format;
const Dump = minidump.Dump;

/// Writes a dump: the header and room for a directory, then what the streams
/// point to, then the streams.
const Builder = struct {
    arena: std.mem.Allocator,
    out: std.ArrayList(u8) = .empty,
    streams: usize = 0,

    const max_streams = 8;
    const dir_off = @sizeOf(format.Header);

    fn init(arena: std.mem.Allocator) !Builder {
        var b: Builder = .{ .arena = arena };
        try b.out.appendNTimes(arena, 0, dir_off + max_streams * @sizeOf(format.Directory));
        return b;
    }

    fn put(b: *Builder, data: []const u8) !u32 {
        const off: u32 = @intCast(b.out.items.len);
        try b.out.appendSlice(b.arena, data);
        return off;
    }

    fn string(b: *Builder, comptime s: []const u8) !u32 {
        const wide = std.unicode.utf8ToUtf16LeStringLiteral(s);
        const off = try b.put(std.mem.asBytes(&@as(u32, @intCast(wide.len * 2))));
        _ = try b.put(std.mem.sliceAsBytes(wide[0 .. wide.len + 1]));
        return off;
    }

    fn stream(b: *Builder, kind: format.StreamKind, parts: []const []const u8) !void {
        const off: u32 = @intCast(b.out.items.len);
        for (parts) |p| _ = try b.put(p);
        const dir: format.Directory = .{ .kind = @backingInt(kind), .location = .{ .foff = off, .size = @as(u32, @intCast(b.out.items.len)) - off } };
        @memcpy(b.out.items[dir_off + b.streams * @sizeOf(format.Directory) ..][0..@sizeOf(format.Directory)], std.mem.asBytes(&dir));
        b.streams += 1;
    }

    fn finish(b: *Builder) []const u8 {
        const h: format.Header = .{ .magic = format.magic, .version = 0xa793, .stream_count = @intCast(b.streams), .directory_foff = dir_off, .checksum = 0, .time_date_stamp = 7, .flags = 0 };
        @memcpy(b.out.items[0..@sizeOf(format.Header)], std.mem.asBytes(&h));
        return b.out.items;
    }
};

fn thread(id: u32, stack: u64, stack_size: u32, context: format.Location) format.Thread {
    return .{ .id = id, .suspend_count = 0, .priority_class = 0, .priority = 0, .teb = 0x9000, .stack = .{ .start = stack, .location = .{ .size = stack_size, .foff = 0 } }, .context = context };
}

test "minidump: threads, modules, the exception and the system are read" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var b: Builder = try .init(arena_state.allocator());

    var context: [arch.x64.wincontext.size]u8 = @splat(0);
    std.mem.writeInt(u64, context[248..256], 0x1_4000_1234, .little);
    std.mem.writeInt(u64, context[152..160], 0x7ff0, .little);
    context[256 + 160 + 16] = 0xab; // xmm1's first byte
    const ctx: format.Location = .{ .foff = try b.put(&context), .size = context.len };
    const name = try b.string("worker");
    const path = try b.string("C:\\made\\up.exe");
    const cv: pe_format.CvHeaderPdb70 = .{ .magic = pe_format.codeview_pdb70_magic, .guid = std.mem.bytesToValue(pe_format.Guid, &@as([16]u8, @splat(5))), .age = 3 };
    const cv_at = try b.put(std.mem.asBytes(&cv));
    _ = try b.put("up.pdb\x00");

    try b.stream(.system_info, &.{std.mem.asBytes(&format.SystemInfo{ .arch = 9, .processor_level = 0, .processor_revision = 0, .processor_count = 4, .product_type = 1, .major_version = 10, .minor_version = 0, .build_number = 26300, .platform_id = 2, .csd_version_foff = 0, .suite_mask = 0, .pad = 0 })});
    try b.stream(.thread_list, &.{ &.{ 2, 0, 0, 0 }, std.mem.asBytes(&thread(11, 0x7000, 0x1000, ctx)), std.mem.asBytes(&thread(12, 0xa000, 0x100, .{ .foff = 0, .size = 0 })) });
    try b.stream(.thread_names, &.{ &.{ 1, 0, 0, 0 }, &.{ 12, 0, 0, 0 }, std.mem.asBytes(&@as(u64, name)) });
    const m: format.Module = .{ .image_base = 0x1_4000_0000, .image_size = 0x5000, .checksum = 1, .time_date_stamp = 0x1234, .name_foff = path, .version_info = std.mem.zeroes(format.FixedFileInfo), .cv_record = .{ .foff = cv_at, .size = @sizeOf(pe_format.CvHeaderPdb70) + 7 }, .misc_record = .{ .foff = 0, .size = 0 }, .pad = 0 };
    try b.stream(.module_list, &.{ &.{ 1, 0, 0, 0 }, std.mem.asBytes(&m), &@as([12]u8, @splat(0)) });
    var ex: format.ExceptionStream = std.mem.zeroes(format.ExceptionStream);
    ex.thread_id = 11;
    ex.exception.code = 0xc0000005;
    ex.exception.address = 0x1_4000_1234;
    ex.exception.parameter_count = 2;
    ex.exception.parameters[1] = 0x10;
    ex.context = ctx;
    try b.stream(.exception, &.{std.mem.asBytes(&ex)});

    var d: Dump = try .init(gpa, b.finish());
    defer d.deinit(gpa);
    try testing.expectEqual(arch.Arch.x64, d.arch());
    try testing.expectEqual(2, d.threads.len);
    try testing.expectEqualStrings("", d.threads[0].name);
    try testing.expectEqualStrings("worker", d.threads[1].name);
    try testing.expectEqual(0x8000, d.threads[0].stack.max);
    try testing.expectEqual(null, d.threadById(13));

    var regs: arch.x64.RegBlock = .{};
    try testing.expect(arch.x64.wincontext.read(&regs, d.threads[0].context));
    try testing.expectEqual(0x1_4000_1234, regs.rip);
    try testing.expectEqual(0x7ff0, regs.rsp);
    try testing.expectEqual(0xab, regs.zmm[1].u8[0]);
    try testing.expect(!arch.x64.wincontext.read(&regs, d.threads[1].context));

    try testing.expectEqual(1, d.modules.len);
    try testing.expectEqualStrings("C:\\made\\up.exe", d.modules[0].path);
    try testing.expectEqual(0x1_4000_5000, d.modules[0].range.max);
    try testing.expectEqualStrings("up.pdb", d.modules[0].codeview.path);
    try testing.expectEqual(3, d.modules[0].codeview.age);

    const e = d.exception orelse return error.NoException;
    try testing.expectEqual(11, e.thread_id);
    try testing.expectEqualSlices(u64, &.{ 0, 0x10 }, e.params());
    try testing.expectEqual(context.len, e.context.len);
}

test "minidump: memory is read across runs that touch, up to a gap" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var b: Builder = try .init(arena_state.allocator());
    const all = try b.put("abcdefghijklmnop");
    const D = format.MemoryDescriptor;
    // out of order, one inside another, one that overlaps the end of another
    const list = [_]D{
        .{ .start = 0x1004, .location = .{ .foff = all + 4, .size = 4 } },
        .{ .start = 0x1000, .location = .{ .foff = all, .size = 6 } },
        .{ .start = 0x1001, .location = .{ .foff = all + 1, .size = 2 } },
        .{ .start = 0x2000, .location = .{ .foff = all + 8, .size = 8 } },
    };
    try b.stream(.memory_list, &.{ &.{ 4, 0, 0, 0 }, std.mem.sliceAsBytes(&list) });
    const list64 = [_]format.MemoryDescriptor64{ .{ .start = 0x1008, .size = 2 }, .{ .start = 0x3000, .size = 3 } };
    try b.stream(.memory64_list, &.{ std.mem.asBytes(&@as(u64, 2)), std.mem.asBytes(&@as(u64, all + 8)), std.mem.sliceAsBytes(&list64) });

    var d: Dump = try .init(gpa, b.finish());
    defer d.deinit(gpa);
    var buf: [16]u8 = undefined;
    try testing.expectEqual(10, d.read(0x1000, &buf));
    try testing.expectEqualStrings("abcdefghij", buf[0..10]);
    try testing.expectEqual(2, d.read(0x1005, buf[0..2]));
    try testing.expectEqualStrings("fg", buf[0..2]);
    try testing.expectEqual(0, d.read(0x100a, &buf));
    try testing.expectEqual(3, d.read(0x3000, &buf));
    try testing.expectEqualStrings("klm", buf[0..3]);
    try testing.expectEqual(0, d.read(0xfff, &buf));
    try testing.expectEqual(0x1000, d.nextReadable(0));
    try testing.expectEqual(0x1003, d.nextReadable(0x1003));
    try testing.expectEqual(0x2000, d.nextReadable(0x100a));
    try testing.expectEqual(null, d.nextReadable(0x3003));
    const r = d.nextRange(0x1003) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(0x1003, r.min);
    try testing.expectEqual(0x1006, r.max);
    try testing.expectEqual(null, d.nextRange(0x3003));
}

test "minidump: a file that is none, or cut short, is told" {
    try testing.expectError(error.NotAMinidump, Dump.init(gpa, ""));
    try testing.expectError(error.NotAMinidump, Dump.init(gpa, "MZ\x90\x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"));
    try testing.expectError(error.TruncatedHeader, Dump.init(gpa, "MDMP\x93\xa7"));

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var b: Builder = try .init(arena_state.allocator());
    const list = [_]format.MemoryDescriptor64{ .{ .start = 0x1000, .size = 0x100 }, .{ .start = 0x2000, .size = 0x100 } };
    const at = b.out.items.len + 16 + @sizeOf(@TypeOf(list));
    // more entries than the stream has, and memory past the end of the file
    try b.stream(.memory64_list, &.{ std.mem.asBytes(&@as(u64, 1 << 60)), std.mem.asBytes(&@as(u64, at)), std.mem.sliceAsBytes(&list) });
    try b.stream(.thread_list, &.{&.{ 0xff, 0xff, 0xff, 0xff }});
    const data = b.finish();
    var d: Dump = try .init(gpa, data);
    defer d.deinit(gpa);
    try testing.expectEqual(1, d.memory.len);
    try testing.expectEqual(4, d.memory[0].vaddr.len());
    try testing.expectEqual(0, d.threads.len);
    try testing.expectError(error.TruncatedHeader, Dump.init(gpa, data[0..40]));
}

test "minidump: a 32-bit program's own dump has the x86 processor's registers" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var b: Builder = try .init(arena_state.allocator());
    var regs: arch.x64.RegBlock = .{};
    regs.rip = 0x0040_1234;
    regs.rsp = 0x0019_ff00;
    regs.zmm[1].u8[3] = 0xab;
    var context: [arch.x86.wincontext.size]u8 = @splat(0);
    _ = arch.x86.wincontext.write(&context, &regs);
    const ctx: format.Location = .{ .foff = try b.put(&context), .size = context.len };
    try b.stream(.system_info, &.{std.mem.asBytes(&format.SystemInfo{ .arch = 0, .processor_level = 0, .processor_revision = 0, .processor_count = 4, .product_type = 1, .major_version = 10, .minor_version = 0, .build_number = 26300, .platform_id = 2, .csd_version_foff = 0, .suite_mask = 0, .pad = 0 })});
    try b.stream(.thread_list, &.{ &.{ 2, 0, 0, 0 }, std.mem.asBytes(&thread(11, 0x7000, 0x1000, ctx)), std.mem.asBytes(&thread(12, 0xa000, 0x100, .{ .foff = 0, .size = 0 })) });

    var d: Dump = try .init(gpa, b.finish());
    defer d.deinit(gpa);
    try testing.expectEqual(arch.Arch.x86, d.arch());
    try testing.expectEqual(arch.Arch.x86, d.programArch());
    const got = d.threadRegisters(&d.threads[0]) orelse return error.NoRegisters;
    try testing.expectEqual(0x0040_1234, got.rip);
    try testing.expectEqual(0x0019_ff00, got.rsp);
    try testing.expectEqual(0xab, got.zmm[1].u8[3]);
    try testing.expect(d.threadRegisters(&d.threads[1]) == null);
    try testing.expectEqual(0x9000, d.threadBlock(&d.threads[0]));
}
