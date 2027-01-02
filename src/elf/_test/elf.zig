//! An ELF image as LLD writes it, read.

const std = @import("std");
const rstd = @import("rstd");
const bins = @import("rstd_test_bins");
const elf = rstd.elf;

const testing = std.testing;

test "elf: sections, segments and symbols" {
    for ([_][]const u8{ bins.elf_c_image, bins.elf_opt_c_image }) |image| {
        const f: elf.File = try .init(image);
        try testing.expectEqual(elf.Machine.X86_64, f.header.machine);
        const range = f.range() orelse return error.NoRange;
        try testing.expectEqual(0, range.min % 0x1000);
        try testing.expect(f.header.entry >= range.min and f.header.entry < range.max);

        const text = f.sectionNamed(".text") orelse return error.NoSection;
        try testing.expect(text.flags.EXECINSTR and text.holds(f.header.entry));
        try testing.expectEqual(text.size, text.content(image).len);
        const zeros = f.sectionNamed(".bss") orelse return error.NoSection;
        try testing.expect(zeros.size >= 300 * 4);
        try testing.expectEqual(0, zeros.content(image).len);
        try testing.expectEqual(null, f.sectionNamed(".none"));

        var it = f.symbols();
        var found: usize = 0;
        while (it.next()) |s| {
            if (std.mem.eql(u8, s.name, "_start")) {
                try testing.expect(s.isFunction());
                try testing.expectEqual(f.header.entry, s.address);
                found += 1;
            }
            if (std.mem.eql(u8, s.name, "elf_ticks")) {
                try testing.expectEqual(std.elf.STT.OBJECT, s.kind);
                const section = f.section(s.section) orelse return error.NoSection;
                const at: usize = @intCast(s.address - section.address);
                try testing.expectEqual(5, std.mem.readInt(u32, section.content(image)[at..][0..4], .little));
                found += 1;
            }
        }
        try testing.expectEqual(2, found);
    }
}

test "elf: what is no image, or cut off" {
    try testing.expectError(error.NotElf, elf.File.init("MZ"));
    try testing.expectError(error.NotElf, elf.File.init(bins.elf_c_image[0..20]));
    var narrow = bins.elf_c_image[0..64].*;
    narrow[std.elf.EI.CLASS] = 1;
    try testing.expectError(error.UnsupportedClass, elf.File.init(&narrow));
    // the headers alone: the section table lies past the end
    const f: elf.File = try .init(bins.elf_c_image[0..64]);
    try testing.expectEqual(null, f.section(1));
    try testing.expectEqual(null, f.range());
    var it = f.symbols();
    try testing.expectEqual(null, it.next());
    try testing.expectEqualStrings("", f.buildId());
}

test "elf: a segment far from the code is not of its range" {
    const Elf64 = std.elf.Elf64;
    var file: [@sizeOf(Elf64.Ehdr) + 3 * @sizeOf(Elf64.Phdr)]u8 = @splat(0);
    @memcpy(file[0..64], bins.elf_c_image[0..64]);
    const h = std.mem.bytesAsValue(Elf64.Ehdr, file[0..@sizeOf(Elf64.Ehdr)]);
    h.phoff = @sizeOf(Elf64.Ehdr);
    h.phnum = 3;
    const base = 0xffffffff81000000;
    for ([_]struct { u64, u64, std.elf.PF }{ .{ 0, 0x1000, .{ .W = true } }, .{ base + 0x200, 0x800, .{ .X = true } }, .{ base + 0x5000, 0x2000, .{ .W = true } } }, 0..) |x, i| {
        const p: Elf64.Phdr = .{ .type = .LOAD, .flags = x[2], .offset = 0, .vaddr = x[0], .paddr = 0, .filesz = 0, .memsz = x[1], .@"align" = 1 };
        @memcpy(file[@sizeOf(Elf64.Ehdr) + i * @sizeOf(Elf64.Phdr) ..][0..@sizeOf(Elf64.Phdr)], std.mem.asBytes(&p));
    }
    const f: elf.File = try .init(&file);
    const range = f.range() orelse return error.NoRange;
    try testing.expectEqual(base, range.min);
    try testing.expectEqual(base + 0x7000, range.max);
}
