//! The program's modules, their source files, and their symbols in symbol
//! stores. Part of `Engine`: each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const pe = @import("../../../pe/__root__.zig");
const Engine = @import("Engine.zig");
const kernel_path = @import("../kernel_path.zig");
const wide = @import("wide.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const ok = Engine.ok;
const L = std.unicode.utf8ToUtf16LeStringLiteral;
const dbg = win32.system.diagnostics.debug;
const kernel32 = win32.kernel32;

pub const Symbols = enum { none, not_loaded, exports, loaded };

pub const Module = struct {
    base: u64,
    size: u32,
    /// The engine's name for it, without its extension.
    name: []const u8,
    path: []const u8,
    symbols: Symbols,
    /// Where its symbols were read from; empty where nowhere.
    symbol_file: []const u8,
};

/// The modules loaded, in `a`.
pub fn modules(e: *Engine, a: Allocator) Error![]Module {
    var loaded: u32 = 0;
    var unloaded: u32 = 0;
    try e.check(e.symbols.GetNumberModules(&loaded, &unloaded));
    var out: std.ArrayList(Module) = .empty;
    for (0..loaded) |i| {
        var base: u64 = 0;
        if (!ok(e.symbols.GetModuleByIndex(@intCast(i), &base))) continue;
        var p: [1]dbg.DEBUG_MODULE_PARAMETERS = undefined;
        if (!ok(e.symbols.GetModuleParameters(1, @ptrCast(&base), 0, &p))) continue;
        const symbols: Symbols = switch (p[0].SymbolType) {
            dbg.DEBUG_SYMTYPE_NONE => .none,
            dbg.DEBUG_SYMTYPE_DEFERRED => .not_loaded,
            dbg.DEBUG_SYMTYPE_EXPORT => .exports,
            else => .loaded,
        };
        try out.append(a, .{
            .base = base,
            .size = p[0].Size,
            .name = try nameOf(e, a, dbg.DEBUG_MODNAME_MODULE, base),
            .path = try nameOf(e, a, dbg.DEBUG_MODNAME_IMAGE, base),
            .symbols = symbols,
            .symbol_file = if (symbols == .loaded) try nameOf(e, a, dbg.DEBUG_MODNAME_SYMBOL_FILE, base) else "",
        });
    }
    return out.items;
}

fn nameOf(e: *Engine, a: Allocator, which: u32, base: u64) Allocator.Error![]const u8 {
    var buf: [1024:0]u16 = undefined;
    var size: u32 = 0;
    if (!ok(e.symbols.GetModuleNameStringWide(which, dbg.DEBUG_ANY_ID, base, &buf, buf.len, &size))) return "";
    return wide.written(a, &buf, size);
}

/// The base of the module `address` is in; null for none.
pub fn moduleBase(e: *Engine, address: u64) ?u64 {
    var base: u64 = 0;
    return if (ok(e.symbols.GetModuleByOffset(address, 0, null, &base))) base else null;
}

/// The source files in the line tables of the module at `base`, in `a`.
pub fn sources(e: *Engine, a: Allocator, base: u64) Allocator.Error![]const []const u8 {
    var files: Files = .{ .a = a };
    _ = e.help.SymEnumSourceFilesW(e.process, base, null, &Files.onFile, &files);
    if (files.failed) return error.OutOfMemory;
    return files.out.items;
}

const Files = struct {
    a: Allocator,
    out: std.ArrayList([]const u8) = .empty,
    failed: bool = false,

    fn onFile(file: ?*dbg.SOURCEFILEW, raw: ?*anyopaque) callconv(.winapi) i32 {
        const f: *Files = @ptrCast(@alignCast(raw orelse return 0));
        const name = (file orelse return 1).FileName orelse return 1;
        f.add(std.mem.span(name)) catch {
            f.failed = true;
            return 0;
        };
        return 1;
    }

    fn add(f: *Files, name: []const u16) Allocator.Error!void {
        try f.out.append(f.a, try wide.to(f.a, name));
    }
};

/// Looks for the symbols of each module that came since the last call in
/// the symbol stores, and has the engine read them from there. A dump's
/// also where the module was when it was written, and a kernel's in the
/// folders of drivers, as a small one has their names alone.
pub fn findSymbols(e: *Engine) Error!void {
    if (e.folders.stores.len == 0 and !e.dump) return;
    var arena: std.heap.ArenaAllocator = .init(e.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var loaded: u32 = 0;
    var unloaded: u32 = 0;
    try e.check(e.symbols.GetNumberModules(&loaded, &unloaded));
    if (e.kernel) for ([_][]const u8{ "System32", "System32\\drivers" }) |sub| {
        try addFolder(e, a, try a.print("{s}\\{s}", .{ try kernel_path.windowsFolder(a), sub }));
    };
    for (0..loaded) |i| {
        var base: u64 = 0;
        if (!ok(e.symbols.GetModuleByIndex(@intCast(i), &base))) continue;
        if (std.mem.findScalar(u64, e.known.items, base) != null) continue;
        try e.known.append(e.gpa, base);
        if (e.dump) {
            const image = try kernel_path.toProgram(a, try nameOf(e, a, dbg.DEBUG_MODNAME_IMAGE, base));
            if (std.Io.Dir.path.dirnameWindows(image)) |folder| try addFolder(e, a, folder);
        }
        if (try pdbOf(e, a, base)) |pdb| _ = try fromStores(e, a, base, pdb);
    }
    if (e.dump) reload(e);
}

/// Has a dump's modules read again from the folders known by now: all at
/// once, as one alone is found by its name only, which the two ntdll.dll of
/// a 32-bit program share.
pub fn reload(e: *Engine) void {
    _ = e.symbols.ReloadWide(L(""));
}

/// Has the engine look in `folder`, where there is one, for a dump's images
/// and symbols.
fn addFolder(e: *Engine, a: Allocator, folder: []const u8) Error!void {
    for (e.looked_in.items) |f| if (std.ascii.eqlIgnoreCase(f, folder)) return;
    try e.looked_in.append(e.gpa, try e.config.allocator().dupe(u8, folder));
    if (!try isThere(a, folder)) return;
    _ = e.symbols.AppendImagePathWide(try wide.from(a, folder));
    _ = e.symbols.AppendSymbolPathWide(try wide.from(a, folder));
}

/// Whether a store has `pdb`, which the engine then reads for the module at
/// `base`.
pub fn fromStores(e: *Engine, a: Allocator, base: u64, pdb: Pdb) Error!bool {
    const id = try pdb.storeId(a);
    for (e.folders.stores) |store| {
        const folder = try wide.backslashed(a, try a.print("{s}\\{s}\\{s}", .{ std.mem.trimEnd(u8, store, "\\/"), pdb.name, id }));
        if (!try isThere(a, try a.print("{s}\\{s}", .{ folder, pdb.name }))) continue;
        try readFrom(e, a, base, folder);
        return true;
    }
    return false;
}

fn isThere(a: Allocator, path: []const u8) Error!bool {
    return kernel32.GetFileAttributesW(try wide.from(a, path)) != win32.storage.file_system.INVALID_FILE_ATTRIBUTES;
}

/// Has the engine read the symbols of the module at `base` again, also from
/// `folder`; a dump's when all its modules' folders are known.
fn readFrom(e: *Engine, a: Allocator, base: u64, folder: []const u8) Error!void {
    _ = e.symbols.AppendSymbolPathWide(try wide.from(a, folder));
    if (e.dump) return;
    // its name goes with its symbols
    const image = try nameOf(e, a, dbg.DEBUG_MODNAME_IMAGE, base);
    _ = e.symbols.ReloadWide(try wide.from(a, try a.print("/u {s}", .{try nameOf(e, a, dbg.DEBUG_MODNAME_MODULE, base)})));
    const name = std.Io.Dir.path.basenameWindows(image);
    // by its base, as a renamed one is not found by name
    _ = e.symbols.ReloadWide(try wide.from(a, try a.print("{s}=0x{x}", .{ name, base })));
}

/// `IMAGE_NT_HEADERS64`, and where its data directories are.
const nt_headers_size = 264;
const nt_directories = nt_headers_size - pe.format.data_directory_count * @sizeOf([2]u32);

/// A PDB as an image names it.
pub const Pdb = struct {
    /// Its file's name.
    name: []const u8,
    guid: [16]u8,
    age: u32,

    /// Its folder in a symbol store, in the one of its name.
    pub fn storeId(p: *const Pdb, a: Allocator) Allocator.Error![]const u8 {
        const g = p.guid;
        return a.print("{X:0>8}{X:0>4}{X:0>4}{X}{X}", .{ std.mem.readInt(u32, g[0..4], .little), std.mem.readInt(u16, g[4..6], .little), std.mem.readInt(u16, g[6..8], .little), g[8..], p.age });
    }
};

/// The PDB of the module at `base`, as the image's debug directory names it;
/// null where it names none.
pub fn pdbOf(e: *Engine, a: Allocator, base: u64) Allocator.Error!?Pdb {
    // zigwin32's own struct puts its small fields four bytes apart (issue #1772)
    var headers: [nt_headers_size]u8 align(8) = undefined;
    if (!ok(e.data.ReadImageNtHeaders(base, @ptrCast(&headers)))) return null;
    const dir = headers[nt_directories + @sizeOf([2]u32) * @as(usize, @backingInt(pe.DataDirectoryIndex.debug)) ..];
    const address = std.mem.readInt(u32, dir[0..4], .little);
    const size = @min(std.mem.readInt(u32, dir[4..8], .little), 4096);
    if (address == 0 or size == 0) return null;
    const raw = try a.alloc(u8, size);
    const got = e.read(base + address, raw);
    var i: usize = 0;
    while (i + @sizeOf(pe.debug_dir.DebugDirectory) <= got) : (i += @sizeOf(pe.debug_dir.DebugDirectory)) {
        const entry = std.mem.bytesToValue(pe.debug_dir.DebugDirectory, raw[i..][0..@sizeOf(pe.debug_dir.DebugDirectory)]);
        if (entry.type != .CODEVIEW or entry.address_of_raw_data == 0) continue;
        const record = try a.alloc(u8, @min(entry.size_of_data, 1024));
        const cv = pe.debug_dir.codeViewAt(record[0..e.read(base + entry.address_of_raw_data, record)], 0);
        if (cv.magic != pe.format.codeview_pdb70_magic) continue;
        const name = std.Io.Dir.path.basenameWindows(cv.path);
        if (name.len == 0) return null;
        return .{ .name = name, .guid = std.mem.toBytes(cv.guid), .age = cv.age };
    }
    return null;
}
