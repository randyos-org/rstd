//! An rgl image put in a window: its pixels drawn on a GDI device context,
//! as a program that draws in software shows each frame.

const sysinfo = @import("builtin");
const win32 = @import("win32").everything;
const RgbaImage = @import("../../rgl/image.zig").RgbaImage;

pub const Error = error{PresentFailed};

/// A DIB header and the masks that let GDI read rgl's pixels, red in the
/// low byte, as they are (`BI_BITFIELDS`).
const Info = extern struct {
    header: win32.BITMAPINFOHEADER,
    masks: [3]u32,
};

/// Draws `image` on `hdc` with its top-left corner at (`x`, `y`); alpha is
/// not blended. Fails when GDI draws nothing, and always off Windows.
pub fn drawImage(hdc: win32.HDC, x: i32, y: i32, image: *const RgbaImage) Error!void {
    if (sysinfo.target.os.tag != .windows) return error.PresentFailed;
    if (image.width == 0 or image.height == 0) return;
    const info: Info = .{
        .header = .{
            .biSize = @sizeOf(win32.BITMAPINFOHEADER),
            .biWidth = @intCast(image.width),
            // negative: the rows top down, as rgl stores them
            .biHeight = -@as(i32, @intCast(image.height)),
            .biPlanes = 1,
            .biBitCount = 32,
            .biCompression = win32.BI_BITFIELDS,
            .biSizeImage = 0,
            .biXPelsPerMeter = 0,
            .biYPelsPerMeter = 0,
            .biClrUsed = 0,
            .biClrImportant = 0,
        },
        .masks = .{ 0x0000ff, 0x00ff00, 0xff0000 },
    };
    const lines = win32.SetDIBitsToDevice(hdc, x, y, image.width, image.height, 0, 0, 0, image.height, image.data.ptr, @ptrCast(&info), win32.DIB_RGB_COLORS);
    if (lines == 0) return error.PresentFailed;
}

test {
    _ = @import("_test/present.zig");
}
