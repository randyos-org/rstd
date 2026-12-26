//! The system's fonts, for a font named by its file's name or by its
//! family rather than by a path. A file's name is looked for in the user's
//! fonts folder and then the Windows one, as the RAD Debugger's font
//! provider does (`fp_font_open`, `src/font_provider/dwrite/
//! font_provider_dwrite.c`, commit d33d0a49 of EpicGames/raddebugger; MIT,
//! Copyright (c) Epic Games Tools); a family is looked up where Windows
//! lists its fonts, the registry's `Fonts` key, the user's first.
const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const advapi32 = win32.advapi32;
const kernel32 = win32.kernel32;
const registry = win32.system.registry;

const fonts_key = std.unicode.utf8ToUtf16LeStringLiteral("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts");

/// The path of the font `name`, a file's name (`consola.ttf`) or a family
/// (`Consolas`, ASCII case ignored), if the system has it; null for a
/// name with a folder in it, which is a path and not looked for.
pub fn find(gpa: Allocator, name: []const u8) Allocator.Error!?[]u8 {
    if (name.len == 0 or std.mem.findAny(u8, name, "\\/:") != null) return null;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const windows_fonts = try windowsFonts(arena);
    const folders = [_]?[]const u8{ try userFonts(arena), windows_fonts };
    for (folders) |folder| {
        const path = try std.fs.path.join(arena, &.{ folder orelse continue, name });
        if (try isFile(arena, path)) return try gpa.dupe(u8, path);
    }
    for ([_]registry.HKEY{ registry.HKEY_CURRENT_USER, registry.HKEY_LOCAL_MACHINE }) |root| {
        const file = try familyFile(arena, root, name) orelse continue;
        const path = if (std.fs.path.isAbsolute(file)) file else try std.fs.path.join(arena, &.{ windows_fonts orelse continue, file });
        if (try isFile(arena, path)) return try gpa.dupe(u8, path);
    }
    return null;
}

/// Whether `entry`, a value's name in the `Fonts` key (`Cambria & Cambria
/// Math (TrueType)`), names the family `name`, or its regular face.
pub fn namesFamily(entry: []const u8, name: []const u8) bool {
    var families = entry;
    // the font's kind, last in parentheses
    if (std.mem.endsWith(u8, families, ")")) if (std.mem.findLast(u8, families, " (")) |at| {
        families = families[0..at];
    };
    var it = std.mem.splitSequence(u8, families, " & ");
    while (it.next()) |family| {
        if (std.ascii.eqlIgnoreCase(family, name)) return true;
        const regular = " Regular";
        if (std.ascii.endsWithIgnoreCase(family, regular) and std.ascii.eqlIgnoreCase(family[0 .. family.len - regular.len], name)) return true;
    }
    return false;
}

/// The file the `Fonts` key of `root` gives the family `name`, as written.
fn familyFile(arena: Allocator, root: registry.HKEY, name: []const u8) Allocator.Error!?[]const u8 {
    var key: ?registry.HKEY = null;
    if (advapi32.RegOpenKeyExW(root, fonts_key, 0, registry.KEY_READ, &key) != .NO_ERROR) return null;
    defer _ = advapi32.RegCloseKey(key);
    var value_name: [16384]u16 = undefined;
    var data: [1024]u16 = undefined;
    var index: u32 = 0;
    while (true) : (index += 1) {
        var name_len: u32 = value_name.len;
        var data_bytes: u32 = @sizeOf(@TypeOf(data));
        var kind: u32 = 0;
        switch (advapi32.RegEnumValueW(key, index, @ptrCast(&value_name), &name_len, null, &kind, @ptrCast(&data), &data_bytes)) {
            .NO_ERROR => {},
            // a value too long for a font's file is no font's
            .ERROR_MORE_DATA => continue,
            else => return null,
        }
        if (kind != @backingInt(registry.REG_SZ) and kind != @backingInt(registry.REG_EXPAND_SZ)) continue;
        const entry = try std.unicode.wtf16LeToWtf8Alloc(arena, value_name[0..name_len]);
        if (!namesFamily(entry, name)) continue;
        var units = data[0 .. data_bytes / 2];
        if (std.mem.findScalar(u16, units, 0)) |end| units = units[0..end];
        return try std.unicode.wtf16LeToWtf8Alloc(arena, units);
    }
}

/// `%LOCALAPPDATA%\Microsoft\Windows\Fonts`, where fonts installed for the
/// user alone go.
fn userFonts(arena: Allocator) Allocator.Error!?[]const u8 {
    var buf: [std.os.windows.PATH_MAX_WIDE]u16 = undefined;
    const n = kernel32.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA"), @ptrCast(&buf), buf.len);
    if (n == 0 or n >= buf.len) return null;
    const local = try std.unicode.wtf16LeToWtf8Alloc(arena, buf[0..n]);
    return try std.fs.path.join(arena, &.{ local, "Microsoft", "Windows", "Fonts" });
}

/// The Windows folder's `Fonts` (`C:\Windows\Fonts`).
fn windowsFonts(arena: Allocator) Allocator.Error!?[]const u8 {
    var buf: [std.os.windows.PATH_MAX_WIDE]u16 = undefined;
    const n = kernel32.GetWindowsDirectoryW(@ptrCast(&buf), buf.len);
    if (n == 0 or n >= buf.len) return null;
    const windows = try std.unicode.wtf16LeToWtf8Alloc(arena, buf[0..n]);
    return try std.fs.path.join(arena, &.{ windows, "Fonts" });
}

fn isFile(arena: Allocator, path: []const u8) Allocator.Error!bool {
    const wide = std.unicode.wtf8ToWtf16LeAllocZ(arena, path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    const attributes = kernel32.GetFileAttributesW(wide);
    if (attributes == std.os.windows.INVALID_FILE_ATTRIBUTES) return false;
    const directory: u32 = @bitCast(win32.storage.file_system.FILE_ATTRIBUTE_DIRECTORY);
    return attributes & directory == 0;
}

test {
    _ = @import("_test/fonts.zig");
}
