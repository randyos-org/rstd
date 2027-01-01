//! The font Windows draws a character with where the text's own font has
//! no glyph for it: DirectWrite's system font fallback, which knows the
//! fonts of every script and the user's languages. It only names the font's
//! file; reading and drawing it is the caller's (`rgl.font.cache`).
const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const Guid = win32.zig.Guid;
const HRESULT = win32.zig.HRESULT;
const dw = win32.graphics.direct_write;
const kernel32 = win32.kernel32;

const FontFallback = @This();

factory: *dw.IDWriteFactory2,
fallback: *dw.IDWriteFontFallback,
/// The user's language, which decides between the shapes of Chinese,
/// Japanese and Korean for the characters they share.
locale: [85:0]u16,

pub const Found = struct {
    /// The font's file; the caller's.
    path: []u8,
    /// Which font of the file, for a collection.
    index: u32,
    /// What Windows multiplies the text's size by for this font.
    scale: f32,
};

/// `NoFontFallback` where DirectWrite cannot be had.
pub fn open() error{NoFontFallback}!FontFallback {
    var self: FontFallback = .{ .factory = undefined, .fallback = undefined, .locale = @splat(0) };
    if (win32.dwrite.DWriteCreateFactory(.SHARED, dw.IID_IDWriteFactory2, @ptrCast(&self.factory)).failed) return error.NoFontFallback;
    errdefer _ = self.factory.IUnknown.Release();
    if (self.factory.GetSystemFontFallback(&self.fallback).failed) return error.NoFontFallback;
    _ = kernel32.GetUserDefaultLocaleName(&self.locale, self.locale.len);
    return self;
}

pub fn close(self: *FontFallback) void {
    _ = self.fallback.IUnknown.Release();
    _ = self.factory.IUnknown.Release();
    self.* = undefined;
}

/// The font Windows draws `codepoint` with in regular text; null when no
/// font has it, or the font is no file on this machine.
pub fn find(self: *const FontFallback, gpa: Allocator, codepoint: u21) Allocator.Error!?Found {
    var source: Source = .{ .locale = &self.locale };
    var utf8: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(codepoint, &utf8) catch return null;
    source.len = std.unicode.utf8ToUtf16Le(&source.text, utf8[0..n]) catch return null;
    var mapped: u32 = 0;
    // null when nothing maps, which the binding's type does not say
    var font: ?*dw.IDWriteFont = null;
    var scale: f32 = 1;
    if (self.fallback.MapCharacters(&source.source, 0, @intCast(source.len), null, null, .NORMAL, .NORMAL, .NORMAL, &mapped, @ptrCast(&font), &scale).failed) return null;
    const f = font orelse return null;
    defer _ = f.IUnknown.Release();
    var face: *dw.IDWriteFontFace = undefined;
    if (f.CreateFontFace(&face).failed) return null;
    defer _ = face.IUnknown.Release();
    var count: u32 = 1;
    var files = [1]?*dw.IDWriteFontFile{null};
    if (face.GetFiles(&count, &files).failed or count != 1) return null;
    const file = files[0] orelse return null;
    defer _ = file.IUnknown.Release();
    return .{ .path = try pathOf(gpa, file) orelse return null, .index = face.GetIndex(), .scale = scale };
}

/// The path of a font's file; null for one that is no local file.
fn pathOf(gpa: Allocator, file: *dw.IDWriteFontFile) Allocator.Error!?[]u8 {
    var key: ?*anyopaque = null;
    var key_size: u32 = 0;
    if (file.GetReferenceKey(&key, &key_size).failed) return null;
    var loader: *dw.IDWriteFontFileLoader = undefined;
    if (file.GetLoader(&loader).failed) return null;
    defer _ = loader.IUnknown.Release();
    var local: *dw.IDWriteLocalFontFileLoader = undefined;
    if (loader.IUnknown.QueryInterface(dw.IID_IDWriteLocalFontFileLoader, @ptrCast(&local)).failed) return null;
    defer _ = local.IUnknown.Release();
    var len: u32 = 0;
    if (local.GetFilePathLengthFromKey(key, key_size, &len).failed) return null;
    const wide = try gpa.allocSentinel(u16, len, 0);
    defer gpa.free(wide);
    if (local.GetFilePathFromKey(key, key_size, wide.ptr, len + 1).failed) return null;
    return try std.unicode.wtf16LeToWtf8Alloc(gpa, wide);
}

/// One character as the text DirectWrite asks about; on the stack for the
/// length of one call, so it counts no references.
const Source = struct {
    source: dw.IDWriteTextAnalysisSource = .{ .vtable = &vtable },
    text: [2]u16 = undefined,
    len: usize = 0,
    locale: [*:0]const u16,

    const vtable: dw.IDWriteTextAnalysisSource.VTable = .{
        .base = .{ .QueryInterface = queryInterface, .AddRef = addRef, .Release = release },
        .GetTextAtPosition = textAt,
        .GetTextBeforePosition = textBefore,
        .GetParagraphReadingDirection = readingDirection,
        .GetLocaleName = localeName,
        .GetNumberSubstitution = numberSubstitution,
    };

    fn of(source: *const dw.IDWriteTextAnalysisSource) *const Source {
        return @fieldParentPtr("source", source);
    }

    fn queryInterface(self: *const win32.system.com.IUnknown, riid: *const Guid, out: **anyopaque) callconv(.winapi) HRESULT {
        for ([_]*const Guid{ win32.system.com.IID_IUnknown, dw.IID_IDWriteTextAnalysisSource }) |iid| {
            if (!std.meta.eql(riid.Bytes, iid.Bytes)) continue;
            out.* = @ptrCast(@constCast(self));
            return win32.foundation.S_OK;
        }
        return win32.foundation.E_NOINTERFACE;
    }

    fn addRef(_: *const win32.system.com.IUnknown) callconv(.winapi) u32 {
        return 1;
    }

    fn release(_: *const win32.system.com.IUnknown) callconv(.winapi) u32 {
        return 1;
    }

    fn textAt(source: *const dw.IDWriteTextAnalysisSource, position: u32, text: ?*const ?*u16, length: ?*u32) callconv(.winapi) HRESULT {
        const self = of(source);
        const at = @min(position, self.len);
        put(text, if (at < self.len) &self.text[at] else null);
        if (length) |l| l.* = @intCast(self.len - at);
        return win32.foundation.S_OK;
    }

    fn textBefore(source: *const dw.IDWriteTextAnalysisSource, position: u32, text: ?*const ?*u16, length: ?*u32) callconv(.winapi) HRESULT {
        const self = of(source);
        const n = @min(position, self.len);
        put(text, if (n > 0) &self.text[0] else null);
        if (length) |l| l.* = @intCast(n);
        return win32.foundation.S_OK;
    }

    fn readingDirection(_: *const dw.IDWriteTextAnalysisSource) callconv(.winapi) dw.DWRITE_READING_DIRECTION {
        return .LEFT_TO_RIGHT;
    }

    fn localeName(source: *const dw.IDWriteTextAnalysisSource, position: u32, length: ?*u32, name: ?*const ?*u16) callconv(.winapi) HRESULT {
        const self = of(source);
        put(name, &self.locale[0]);
        if (length) |l| l.* = @intCast(self.len - @min(position, self.len));
        return win32.foundation.S_OK;
    }

    fn numberSubstitution(source: *const dw.IDWriteTextAnalysisSource, position: u32, length: ?*u32, substitution: **dw.IDWriteNumberSubstitution) callconv(.winapi) HRESULT {
        const self = of(source);
        @as(*?*dw.IDWriteNumberSubstitution, @ptrCast(substitution)).* = null;
        if (length) |l| l.* = @intCast(self.len - @min(position, self.len));
        return win32.foundation.S_OK;
    }

    /// The bindings write an out parameter's pointer as const.
    fn put(out: ?*const ?*u16, text: ?*const u16) void {
        if (out) |o| @constCast(o).* = @constCast(text);
    }
};

test {
    _ = @import("_test/font_fallback.zig");
}
