//! An rgl image put in a window: its pixels drawn on a GDI device context,
//! as a program that draws in software shows each frame.

const sysinfo = @import("builtin");
const std = @import("std");
const win32 = @import("win32").everything;
const RgbaImage = @import("../../rgl/image.zig").RgbaImage;

pub const Error = error{ PresentFailed, BufferTooSmall };

/// Draws `image` on `hdc` with its top-left corner at (`x`, `y`); alpha is
/// not blended. The pixels are copied blue first into `bgra`, 4 bytes a
/// pixel, which GDI reads far faster than rgl's red-first order. Fails when
/// GDI draws nothing, and always off Windows.
pub fn drawImage(hdc: win32.HDC, x: i32, y: i32, image: *const RgbaImage, bgra: []u8) Error!void {
    if (sysinfo.target.os.tag != .windows) return error.PresentFailed;
    if (image.width == 0 or image.height == 0) return;
    const n = @as(usize, image.width) * image.height;
    if (bgra.len < n * 4) return error.BufferTooSmall;
    for (image.data[0..n], 0..) |p, i| bgra[i * 4 ..][0..4].* = .{ p.b, p.g, p.r, p.a };
    var info = std.mem.zeroes(win32.BITMAPINFO);
    info.bmiHeader = .{
        .biSize = @sizeOf(win32.BITMAPINFOHEADER),
        .biWidth = @intCast(image.width),
        // negative: the rows top down, as rgl stores them
        .biHeight = -@as(i32, @intCast(image.height)),
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = win32.BI_RGB,
        .biSizeImage = 0,
        .biXPelsPerMeter = 0,
        .biYPelsPerMeter = 0,
        .biClrUsed = 0,
        .biClrImportant = 0,
    };
    const lines = win32.SetDIBitsToDevice(hdc, x, y, image.width, image.height, 0, 0, 0, image.height, bgra.ptr, &info, win32.DIB_RGB_COLORS);
    if (lines == 0) return error.PresentFailed;
}

test {
    _ = @import("_test/present.zig");
}
