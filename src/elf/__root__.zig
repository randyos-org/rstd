//! Reading a 64-bit little-endian ELF image: its sections, segments,
//! symbols and build ID, over `std.elf`'s records. For debuggers and
//! converters, so nothing here maps or runs one. Everything is slices of the
//! file's bytes; what lies outside of them reads as empty. RSTD's own.

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;

const elf = std.elf;
const Ehdr = elf.Elf64.Ehdr;
const Shdr = elf.Elf64.Shdr;
const Phdr = elf.Elf64.Phdr;
const Sym = elf.Elf64.Sym;

pub const Machine = elf.EM;

pub const Error = error{
    /// No ELF file, or its header is cut off.
    NotElf,
    /// A 32-bit or big-endian one.
    UnsupportedClass,
};

/// Whether `data` begins as an ELF file does.
pub fn checkMagic(data: []const u8) bool {
    return std.mem.startsWith(u8, data, elf.MAGIC);
}

pub const Section = struct {
    name: []const u8,
    kind: elf.SHT,
    flags: elf.SHF,
    /// Where it is loaded; 0 for one that is not.
    address: u64,
    size: u64,
    offset: u64,
    link: u32,

    /// The bytes it has in the file; none for one of zeros.
    pub fn content(s: *const Section, data: []const u8) []const u8 {
        return if (s.kind == .NOBITS) "" else bytes.clampedSlice(data, s.offset, s.offset +| s.size);
    }

    /// Whether the program has it in memory at `at`.
    pub fn holds(s: *const Section, at: u64) bool {
        return s.flags.ALLOC and at >= s.address and at - s.address < s.size;
    }
};

pub const Segment = struct {
    kind: elf.PT,
    flags: elf.PF,
    address: u64,
    offset: u64,
    file_size: u64,
    size: u64,
};

pub const Symbol = struct {
    name: []const u8,
    address: u64,
    size: u64,
    kind: elf.STT,
    /// The index of its section, or one of the reserved numbers.
    section: u16,

    pub fn isFunction(s: *const Symbol) bool {
        return s.kind == .FUNC and s.section != elf.SHN_UNDEF;
    }
};

/// An image's headers.
pub const File = struct {
    data: []const u8,
    header: Ehdr,

    pub fn init(data: []const u8) Error!File {
        if (!checkMagic(data)) return error.NotElf;
        const h = bytes.readAt(Ehdr, data, 0) orelse return error.NotElf;
        const wide = @backingInt(elf.CLASS.@"64");
        const little = @backingInt(elf.DATA.@"2LSB");
        if (data[elf.EI.CLASS] != wide or data[elf.EI.DATA] != little) return error.UnsupportedClass;
        return .{ .data = data, .header = h };
    }

    pub fn sectionCount(f: *const File) usize {
        return if (f.header.shentsize == @sizeOf(Shdr)) f.header.shnum else 0;
    }

    pub fn section(f: *const File, i: usize) ?Section {
        const s = f.shdr(i) orelse return null;
        const names = f.shdr(f.header.shstrndx) orelse return null;
        return .{
            .name = f.string(names, s.name),
            .kind = s.type,
            .flags = s.flags.shf,
            .address = s.addr,
            .size = s.size,
            .offset = s.offset,
            .link = s.link,
        };
    }

    /// The first section of a name.
    pub fn sectionNamed(f: *const File, name: []const u8) ?Section {
        for (0..f.sectionCount()) |i| {
            const s = f.section(i) orelse continue;
            if (std.mem.eql(u8, s.name, name)) return s;
        }
        return null;
    }

    pub fn segmentCount(f: *const File) usize {
        return if (f.header.phentsize == @sizeOf(Phdr)) f.header.phnum else 0;
    }

    pub fn segment(f: *const File, i: usize) ?Segment {
        if (i >= f.segmentCount()) return null;
        const p = bytes.readAt(Phdr, f.data, f.header.phoff +| i * @sizeOf(Phdr)) orelse return null;
        return .{ .kind = p.type, .flags = p.flags, .address = p.vaddr, .offset = p.offset, .file_size = p.filesz, .size = p.memsz };
    }

    /// The addresses the image is linked for, from a page's start on. A part
    /// farther than 2 GB from the code, as Linux's data of each processor at
    /// 0, is not of them; null for an image that loads nothing.
    pub fn range(f: *const File) ?bytes.Range {
        const reach = 1 << 31;
        const code = for (0..f.segmentCount()) |i| {
            const p = f.segment(i) orelse continue;
            if (p.kind == .LOAD and p.flags.X and p.size != 0) break p.address;
        } else for (0..f.segmentCount()) |i| {
            const p = f.segment(i) orelse continue;
            if (p.kind == .LOAD and p.size != 0) break p.address;
        } else return null;
        var out: bytes.Range = .{ .min = code, .max = code };
        for (0..f.segmentCount()) |i| {
            const p = f.segment(i) orelse continue;
            if (p.kind != .LOAD or p.size == 0) continue;
            if (@max(p.address, code) - @min(p.address, code) >= reach) continue;
            out.min = @min(out.min, p.address);
            out.max = @max(out.max, p.address +| p.size);
        }
        out.min = std.mem.alignBackward(u64, out.min, 0x1000);
        return out;
    }

    /// The linker's hash of the image, from its note; empty without one.
    pub fn buildId(f: *const File) []const u8 {
        for (0..f.sectionCount()) |i| {
            const s = f.section(i) orelse continue;
            if (s.kind != .NOTE) continue;
            if (buildIdNote(s.content(f.data))) |id| return id;
        }
        for (0..f.segmentCount()) |i| {
            const p = f.segment(i) orelse continue;
            if (p.kind != .NOTE) continue;
            if (buildIdNote(bytes.clampedSlice(f.data, p.offset, p.offset +| p.file_size))) |id| return id;
        }
        return "";
    }

    /// The symbols the linker kept, or those of the dynamic linker.
    pub fn symbols(f: *const File) Symbols {
        for ([_]elf.SHT{ .SYMTAB, .DYNSYM }) |kind| {
            for (0..f.sectionCount()) |i| {
                const s = f.shdr(i) orelse continue;
                if (s.type != kind) continue;
                const strings = f.shdr(s.link) orelse continue;
                return .{ .file = f, .raw = bytes.clampedSlice(f.data, s.offset, s.offset +| s.size), .strings = strings };
            }
        }
        return .{ .file = f, .raw = "", .strings = undefined };
    }

    fn shdr(f: *const File, i: usize) ?Shdr {
        if (i >= f.sectionCount()) return null;
        return bytes.readAt(Shdr, f.data, f.header.shoff +| i * @sizeOf(Shdr));
    }

    fn string(f: *const File, table: Shdr, off: u64) []const u8 {
        const all = bytes.clampedSlice(f.data, table.offset, table.offset +| table.size);
        return bytes.cstrAt(all, off);
    }
};

pub const Symbols = struct {
    file: *const File,
    raw: []const u8,
    strings: Shdr,
    i: usize = 0,

    pub fn next(it: *Symbols) ?Symbol {
        const s = bytes.readAt(Sym, it.raw, it.i * @sizeOf(Sym)) orelse return null;
        it.i += 1;
        return .{
            .name = it.file.string(it.strings, s.name),
            .address = s.value,
            .size = s.size,
            .kind = s.info.type,
            .section = s.shndx,
        };
    }
};

fn buildIdNote(notes: []const u8) ?[]const u8 {
    var at: u64 = 0;
    while (bytes.readAt([3]u32, notes, at)) |h| {
        const name_at = at + 12;
        const id_at = name_at + std.mem.alignForward(u64, h[0], 4);
        const id = bytes.clampedSlice(notes, id_at, id_at + h[1]);
        if (h[2] == elf.NT_GNU_BUILD_ID and std.mem.eql(u8, bytes.clampedSlice(notes, name_at, name_at + h[0]), "GNU\x00")) return id;
        at = id_at + std.mem.alignForward(u64, h[1], 4);
    }
    return null;
}

test {
    _ = @import("_test/elf.zig");
}
