//! An image on the clipboard, as a PNG file: the one a program put there
//! as `PNG` (browsers, Snipping Tool, Office), else the bitmap Windows has
//! of every image (`CF_DIB`), written as PNG.
const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const dib = @import("../../rgl/codecs/dib.zig");
const png = @import("../../rgl/codecs/png/__root__.zig");

const kernel32 = win32.kernel32;
const user32 = win32.user32;

const bitmap = @backingInt(win32.system.ole.CF_DIB);

pub const GetError = dib.DecodeError || error{ClipboardBusy};

/// The number of the format `PNG`; 0 when it cannot be had.
fn pngFormat() u32 {
    return user32.RegisterClipboardFormatW(std.unicode.utf8ToUtf16LeStringLiteral("PNG"));
}

/// Whether the clipboard holds an image
pub fn hasImage() bool {
    const p = pngFormat();
    return p != 0 and user32.IsClipboardFormatAvailable(p) != 0 or user32.IsClipboardFormatAvailable(bitmap) != 0;
}

/// The clipboard's image as a PNG file, allocated with `gpa`; null when it
/// holds none
pub fn getPng(gpa: std.mem.Allocator, owner: ?win32.foundation.HWND) GetError!?[]u8 {
    if (!hasImage()) return null;
    const raw = blk: {
        if (user32.OpenClipboard(owner) == 0) return error.ClipboardBusy;
        defer _ = user32.CloseClipboard();
        const p = pngFormat();
        if (p != 0) if (try held(gpa, p)) |file| return file;
        break :blk try held(gpa, bitmap) orelse return null;
    };
    defer gpa.free(raw);
    var img = try dib.decode(gpa, raw);
    defer img.deinit(gpa);
    return try png.encode(gpa, &img);
}

/// The bytes the open clipboard has in `format`, in `gpa`
fn held(gpa: std.mem.Allocator, format: u32) error{OutOfMemory}!?[]u8 {
    const handle = user32.GetClipboardData(format) orelse return null;
    const memory: isize = @bitCast(@intFromPtr(handle));
    const locked = kernel32.GlobalLock(memory) orelse return null;
    defer _ = kernel32.GlobalUnlock(memory);
    const bytes: [*]const u8 = @ptrCast(locked);
    return try gpa.dupe(u8, bytes[0..kernel32.GlobalSize(memory)]);
}

test "clipboard image: the calls are there" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    // the clipboard itself is the user's; this only asks what it holds
    _ = hasImage();
    _ = &getPng;
}
