//! An rgl image put in a window: its pixels drawn on a GDI device context,
//! as a program that draws in software shows each frame.

const sysinfo = @import("builtin");
const std = @import("std");
const rstd = @import("rstd");
const win32 = @import("win32").everything;
const RgbaImage = @import("../../rgl/image.zig").RgbaImage;
const PixelBox = rstd.rgl.rect.PixelBox;

pub const Error = error{ PresentFailed, BufferTooSmall, PartOutside };

/// Draws `image` on `hdc` with its top-left corner at (`x`, `y`); alpha is
/// not blended. The pixels are copied blue first into `bgra`, 4 bytes a
/// pixel, which GDI reads far faster than rgl's red-first order. Fails when
/// GDI draws nothing, and always off Windows.
pub fn drawImage(hdc: win32.HDC, x: i32, y: i32, image: *const RgbaImage, bgra: []u8) Error!void {
    return drawPart(hdc, x, y, image, bgra, .{ .x0 = 0, .y0 = 0, .x1 = image.width, .y1 = image.height });
}

/// `drawImage` for the part `part` of `image` alone, which lands where it
/// would in the whole; only that part of `bgra` is written. Fails as
/// `drawImage` does, and with `error.PartOutside` for a part past the
/// image's edges.
pub fn drawPart(hdc: win32.HDC, x: i32, y: i32, image: *const RgbaImage, bgra: []u8, part: PixelBox) Error!void {
    if (sysinfo.target.os.tag != .windows) return error.PresentFailed;
    if (part.x1 > image.width or part.y1 > image.height) return error.PartOutside;
    if (part.x0 >= part.x1 or part.y0 >= part.y1) return;
    const n = @as(usize, image.width) * image.height;
    if (bgra.len < n * 4) return error.BufferTooSmall;
    for (part.y0..part.y1) |row| {
        const at = row * image.width;
        for (image.data[at + part.x0 .. at + part.x1], at + part.x0..) |p, i| bgra[i * 4 ..][0..4].* = .{ p.b, p.g, p.r, p.a };
    }
    const rows = part.y1 - part.y0;
    var info = std.mem.zeroes(win32.BITMAPINFO);
    info.bmiHeader = .{
        .biSize = @sizeOf(win32.BITMAPINFOHEADER),
        .biWidth = @intCast(image.width),
        // negative: the rows top down, as rgl stores them; the part's rows alone
        .biHeight = -@as(i32, @intCast(rows)),
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = win32.BI_RGB,
        .biSizeImage = 0,
        .biXPelsPerMeter = 0,
        .biYPelsPerMeter = 0,
        .biClrUsed = 0,
        .biClrImportant = 0,
    };
    const first = bgra[@as(usize, part.y0) * image.width * 4 ..];
    const px: i32 = @intCast(part.x0);
    const py: i32 = @intCast(part.y0);
    const lines = win32.SetDIBitsToDevice(hdc, x + px, y + py, part.x1 - part.x0, rows, px, 0, 0, rows, first.ptr, &info, win32.DIB_RGB_COLORS);
    if (lines == 0) return error.PresentFailed;
}

test {
    _ = @import("_test/present.zig");
}
