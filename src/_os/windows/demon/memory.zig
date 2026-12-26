//! Reading and writing another process's memory, and the strings, thread
//! addresses and image headers in it. A port of the RAD Debugger's
//! `w32_dmn_process_read`, `w32_dmn_process_write`,
//! `w32_dmn_str8_cstring_from_process_vaddr`, `w32_dmn_read_memory_str16`,
//! the thread address helpers, `w32_dmn_full_path_from_module` and
//! `w32_dmn_module_info_from_process_module`
//! (`src/win32/demon/win32_demon.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. The image
//! headers are `std.coff`'s.

const std = @import("std");
const win32 = @import("win32");
const demon = @import("../../../demon/__root__.zig");
const arch = @import("../../../arch/__root__.zig");

const kernel32 = win32.kernel32;
const coff = std.coff;
const vmem = win32.system.memory;
const HANDLE = win32.foundation.HANDLE;
const Allocator = std.mem.Allocator;
const ModuleInfo = demon.ModuleInfo;

/// Whether the byte at `vaddr` is an int3's, of one byte or two.
pub fn isInt3(process: HANDLE, vaddr: u64) bool {
    var b: [1]u8 = undefined;
    return read(process, vaddr, &b) == 1 and (b[0] == 0xcc or b[0] == 0xcd);
}

/// Reads `dst.len` bytes at `vaddr`, stopping at the first failure; the
/// count read; `w32_dmn_process_read`.
pub fn read(process: HANDLE, vaddr: u64, dst: []u8) u64 {
    var done: usize = 0;
    while (done < dst.len) {
        var got: usize = 0;
        const at: usize = @intCast(vaddr + done);
        // `got` is not to be trusted when the call fails
        if (kernel32.ReadProcessMemory(process, @ptrFromInt(at), dst[done..].ptr, dst.len - done, &got) == 0) break;
        if (got == 0) break;
        done += got;
    }
    return done;
}

/// The pages from `vaddr` on that are committed and can be read: the first
/// range of them, as Windows keeps them, or its part from `vaddr` on.
pub fn nextReadable(process: HANDLE, vaddr: u64) ?demon.Range {
    var at = vaddr;
    while (std.math.cast(usize, at)) |addr| {
        var info: vmem.MEMORY_BASIC_INFORMATION = undefined;
        if (kernel32.VirtualQueryEx(process, @ptrFromInt(addr), &info, @sizeOf(vmem.MEMORY_BASIC_INFORMATION)) == 0) return null;
        const max = @as(u64, @intFromPtr(info.BaseAddress)) +| info.RegionSize;
        if (max <= at) return null;
        if (info.State.COMMIT != 0 and info.Protect.PAGE_NOACCESS == 0 and info.Protect.PAGE_GUARD == 0) return .{ .min = at, .max = max };
        at = max;
    }
    return null;
}

/// Reads a `T` at `vaddr`, or null where it cannot all be read.
pub fn readValue(comptime T: type, process: HANDLE, vaddr: u64) ?T {
    var v: T = undefined;
    if (read(process, vaddr, std.mem.asBytes(&v)) != @sizeOf(T)) return null;
    return v;
}

/// Writes `src` at `vaddr`; false at the first failure;
/// `w32_dmn_process_write`.
pub fn write(process: HANDLE, vaddr: u64, src: []const u8) bool {
    var done: usize = 0;
    while (done < src.len) {
        var put: usize = 0;
        const at: usize = @intCast(vaddr + done);
        if (kernel32.WriteProcessMemory(process, @ptrFromInt(at), src[done..].ptr, src.len - done, &put) == 0) return false;
        if (put == 0) return false;
        done += put;
    }
    return true;
}

/// The zero-terminated string at `vaddr`, up to 16 KiB, in chunks that
/// shrink where a read fails; `w32_dmn_str8_cstring_from_process_vaddr`.
pub fn cstring(gpa: Allocator, process: HANDLE, vaddr: u64) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var chunk: [256]u8 = undefined;
    var size: usize = chunk.len;
    var at = vaddr;
    const end = vaddr + 16384;
    while (at < end) {
        var got: u64 = 0;
        while (got == 0 and size != 0) {
            got = read(process, at, chunk[0..size]);
            if (got == 0) size /= 2;
        }
        if (got == 0) break;
        at += got;
        const n: usize = @intCast(got);
        const zero = std.mem.findScalar(u8, chunk[0..n], 0);
        try out.appendSlice(gpa, chunk[0 .. zero orelse n]);
        if (zero != null) break;
    }
    return out.toOwnedSlice(gpa);
}

/// The zero-terminated UTF-16 string at `vaddr`; `w32_dmn_read_memory_str16`.
pub fn cstring16(gpa: Allocator, process: HANDLE, vaddr: u64) Allocator.Error![]u16 {
    var out: std.ArrayList(u16) = .empty;
    errdefer out.deinit(gpa);
    var block: [128]u16 = undefined;
    var cap: usize = block.len;
    var at = vaddr;
    while (true) {
        while (cap > 0 and read(process, at, std.mem.sliceAsBytes(block[0..cap])) == 0) cap /= 2;
        if (cap == 0) break;
        at += cap * 2;
        const zero = std.mem.findScalar(u16, block[0..cap], 0);
        try out.appendSlice(gpa, block[0 .. zero orelse cap]);
        if (zero != null) break;
    }
    return out.toOwnedSlice(gpa);
}

/// The thread information block of a thread of `a`, from the 64-bit one
/// Windows says: a WOW64 thread's own, where the other's exception list is.
pub fn threadBlock(process: HANDLE, a: arch.Arch, tlb_vaddr: u64) u64 {
    if (a != .x86) return tlb_vaddr;
    const at = readValue(u64, process, tlb_vaddr) orelse return 0;
    // NT_TIB32's Self
    return if ((readValue(u32, process, at +% 0x18) orelse 0) == at) at else 0;
}

/// The base of a thread's stack, from its thread information block;
/// `w32_dmn_thread_stack_base_vaddr_from_tlb_vaddr`, whose read lands in a
/// shadowed local, so that it always gives 0; here the read is kept.
pub fn stackBaseVaddr(process: HANDLE, a: arch.Arch, tlb_vaddr: u64) u64 {
    return switch (a) {
        // NT_TIB's StackBase
        .x64 => readValue(u64, process, tlb_vaddr + 8) orelse 0,
        .x86 => readValue(u32, process, tlb_vaddr + 4) orelse 0,
        else => 0,
    };
}

/// Where a thread's TLS slot array pointer is;
/// `w32_dmn_thread_tls_root_vaddr_from_tlb_vaddr`.
pub fn tlsRootVaddr(a: arch.Arch, tlb_vaddr: u64) u64 {
    return switch (a) {
        .x64 => tlb_vaddr + 88,
        .x86 => tlb_vaddr + 44,
        else => 0,
    };
}

/// A thread's description, in `gpa`'s memory; empty where it has none.
pub fn threadName(gpa: Allocator, thread: HANDLE) Allocator.Error![]u8 {
    var name: ?[*:0]u16 = null;
    if (kernel32.GetThreadDescription(thread, &name).failed) return gpa.dupe(u8, "");
    const p = name orelse return gpa.dupe(u8, "");
    defer _ = kernel32.LocalFree(@bitCast(@intFromPtr(p)));
    return std.unicode.utf16LeToUtf8Alloc(gpa, std.mem.span(p)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => gpa.dupe(u8, ""),
    };
}

/// Drops the `\\?\` that final paths start with.
fn stripExtended(comptime T: type, path: []const T) []const T {
    const prefix = [_]T{ '\\', '\\', '?', '\\' };
    return if (std.mem.startsWith(T, path, &prefix)) path[4..] else path;
}

/// The path of the file behind `file`, in `gpa`'s memory; empty where
/// Windows has none.
fn finalPath(gpa: Allocator, file: HANDLE) Allocator.Error![]u16 {
    var probe: [1:0]u16 = .{0};
    const cap = kernel32.GetFinalPathNameByHandleW(file, &probe, 0, .NORMALIZED);
    if (cap == 0) return &.{};
    const buf = try gpa.alloc(u16, cap);
    defer gpa.free(buf);
    const n = kernel32.GetFinalPathNameByHandleW(file, @ptrCast(buf.ptr), cap, .NORMALIZED);
    if (n == 0 or n >= cap) return &.{};
    return gpa.dupe(u16, buf[0..n]);
}

/// Where a module's path is found: its file, the process's image name for
/// the main module, or the name the loader reported.
pub const PathSources = struct {
    file: ?HANDLE = null,
    process: HANDLE,
    is_main: bool = false,
    /// Where a pointer to the name is.
    name_pointer_vaddr: u64 = 0,
    name_is_unicode: bool = false,
    /// The process's, for the size of that pointer.
    arch: arch.Arch = .x64,
};

/// A module's path in UTF-8, by the first of its sources that gives one;
/// `w32_dmn_full_path_from_module`.
pub fn modulePath(gpa: Allocator, src: PathSources) Allocator.Error![]u8 {
    var path16: []u16 = &.{};
    defer gpa.free(path16);
    if (src.file) |f| path16 = try finalPath(gpa, f);
    if (path16.len == 0 and src.is_main) {
        var buf: [4096]u16 = undefined;
        var size: u32 = buf.len;
        if (kernel32.QueryFullProcessImageNameW(src.process, .WIN32, @ptrCast(&buf), &size) != 0) {
            path16 = try gpa.dupe(u16, buf[0..size]);
        }
    }
    if (path16.len == 0 and src.name_pointer_vaddr != 0) {
        var name_ptr: u64 = 0;
        const ptr_size = src.arch.byteSize();
        if (read(src.process, src.name_pointer_vaddr, std.mem.asBytes(&name_ptr)[0..ptr_size]) != 0 and name_ptr != 0) {
            if (src.name_is_unicode) {
                path16 = try cstring16(gpa, src.process, name_ptr);
            } else {
                const p8 = try cstring(gpa, src.process, name_ptr);
                defer gpa.free(p8);
                return gpa.dupe(u8, stripExtended(u8, p8));
            }
        }
    }
    return std.unicode.utf16LeToUtf8Alloc(gpa, stripExtended(u16, path16)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => gpa.dupe(u8, ""),
    };
}

const cv_pdb20_magic: u32 = 0x3031424e;
const cv_pdb70_magic: u32 = 0x53445352;
const cv_rdi_magic: u32 = 0x30494452;

/// What a loaded image's headers say, read from the process; strings in
/// `arena`; `w32_dmn_module_info_from_process_module`.
pub fn moduleInfo(arena: Allocator, src: PathSources, base: u64, dbg_path_vaddr: u64) Allocator.Error!*ModuleInfo {
    const info = try arena.create(ModuleInfo);
    info.* = .{};
    const p = src.process;

    var good = true;
    var lfanew: u32 = 0;
    if (readValue([2]u8, p, base)) |mz| good = std.mem.eql(u8, &mz, "MZ") else good = false;
    if (good) lfanew = readValue(u32, p, base + coff.pe_pointer_offset) orelse 0;
    if (good) {
        const sig = readValue([4]u8, p, base + lfanew) orelse [4]u8{ 0, 0, 0, 0 };
        good = std.mem.eql(u8, &sig, coff.pe_signature);
    }
    const file_header_off: u64 = lfanew + 4;
    var header = std.mem.zeroes(coff.Header);
    if (good) header = readValue(coff.Header, p, base + file_header_off) orelse header;
    const image_arch = if (good) arch.Arch.fromCoffMachine(header.machine) else .null;

    const module_path = try modulePath(arena, src);

    const opt_size: u64 = header.size_of_optional_header;
    const opt_min = file_header_off + @sizeOf(coff.Header);
    var debug_info_path: []const u8 = "";
    if (opt_size > 0) {
        const magic = readValue(coff.OptionalHeader.Magic, p, base + opt_min) orelse .PE32;
        var dir_off: u64 = 0;
        var dir_count: u64 = 0;
        switch (magic) {
            .PE32 => if (readValue(coff.OptionalHeader.PE32, p, base + opt_min)) |o| {
                info.vsize = o.size_of_image;
                info.entry_point_voff = o.standard.address_of_entry_point;
                dir_off = @sizeOf(coff.OptionalHeader.PE32);
                dir_count = o.number_of_rva_and_sizes;
            },
            .@"PE32+" => if (readValue(coff.OptionalHeader.@"PE32+", p, base + opt_min)) |o| {
                info.vsize = o.size_of_image;
                info.entry_point_voff = o.standard.address_of_entry_point;
                dir_off = @sizeOf(coff.OptionalHeader.@"PE32+");
                dir_count = o.number_of_rva_and_sizes;
            },
            _ => {},
        }
        const dir_max = (opt_size -| dir_off) / @sizeOf(coff.ImageDataDirectory);
        dir_count = @min(dir_count, dir_max);
        const dirs_at = base + opt_min + dir_off;
        const Dir = coff.IMAGE.DIRECTORY_ENTRY;

        const sec_at = base + opt_min + opt_size;
        const sec_count: u64 = header.number_of_sections;

        if (dir_count > @backingInt(Dir.EXCEPTION)) {
            if (readValue(coff.ImageDataDirectory, p, dirs_at + 8 * @as(u64, @backingInt(Dir.EXCEPTION)))) |d| {
                info.pe_intel_pdatas_vaddr_range = .{ .min = base + d.virtual_address, .max = base + d.virtual_address + d.size };
            }
        }

        if (dir_count > @backingInt(Dir.TLS)) {
            if (readValue(coff.ImageDataDirectory, p, dirs_at + 8 * @as(u64, @backingInt(Dir.TLS)))) |d| {
                const T64 = coff.TlsDirectoryEntry(.@"PE32+");
                const T32 = coff.TlsDirectoryEntry(.PE32);
                if (d.size == @sizeOf(T64)) {
                    if (readValue(T64, p, base + d.virtual_address)) |t| info.tls_index = readValue(u64, p, t.tls_index_va) orelse 0;
                } else if (d.size == @sizeOf(T32)) {
                    if (readValue(T32, p, base + d.virtual_address)) |t| info.tls_index = readValue(u32, p, t.tls_index_va) orelse 0;
                }
            }
        }

        // a COFF symbol table hints at DWARF in the image itself
        if (header.pointer_to_symbol_table != 0) debug_info_path = module_path;

        if (debug_info_path.len == 0 and dir_count > @backingInt(Dir.DEBUG)) {
            if (readValue(coff.ImageDataDirectory, p, dirs_at + 8 * @as(u64, @backingInt(Dir.DEBUG)))) |d| {
                const n = d.size / @sizeOf(coff.DebugDirectoryEntry);
                for (0..n) |i| {
                    const at = base + d.virtual_address + i * @sizeOf(coff.DebugDirectoryEntry);
                    const entry = readValue(coff.DebugDirectoryEntry, p, at) orelse continue;
                    if (entry.type != .CODEVIEW) continue;
                    const cv = base + entry.address_of_raw_data;
                    switch (readValue(u32, p, cv) orelse 0) {
                        cv_pdb20_magic => if (readValue(extern struct { magic: u32, offset: u32, time_stamp: u32, age: u32 }, p, cv)) |h| {
                            info.debug_info_timestamp = h.time_stamp;
                            info.debug_info_age = h.age;
                            debug_info_path = try cstring(arena, p, cv + 16);
                        },
                        cv_pdb70_magic => if (readValue(extern struct { magic: u32, guid: [16]u8, age: u32 }, p, cv)) |h| {
                            info.debug_info_guid = h.guid;
                            info.debug_info_age = h.age;
                            debug_info_path = try cstring(arena, p, cv + 24);
                        },
                        cv_rdi_magic => if (readValue(extern struct { magic: u32, guid: [16]u8 }, p, cv)) |h| {
                            info.debug_info_guid = h.guid;
                            debug_info_path = try cstring(arena, p, cv + 20);
                        },
                        else => {},
                    }
                }
            }
        }

        for (0..sec_count) |i| {
            const sec = readValue(coff.SectionHeader, p, sec_at + i * @sizeOf(coff.SectionHeader)) orelse break;
            const name = std.mem.sliceTo(&sec.name, 0);
            if (std.mem.eql(u8, name, ".raddbg")) {
                info.raddbg_info_voff_range = .{ .min = sec.virtual_address, .max = sec.virtual_address + sec.virtual_size };
            } else if (std.mem.eql(u8, name, ".rdbgia")) {
                info.raddbg_is_attached_marker_voff = sec.virtual_address;
            }
        }
    }

    if (dbg_path_vaddr != 0) {
        const override = try cstring(arena, p, dbg_path_vaddr);
        if (override.len != 0) debug_info_path = override;
    }

    info.arch = image_arch;
    info.module_path = module_path;
    info.debug_info_path = debug_info_path;
    return info;
}
