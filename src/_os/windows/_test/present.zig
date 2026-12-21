//! Tests: an image drawn on a memory device context and read back.

const std = @import("std");
const sysinfo = @import("builtin");
const present = @import("../present.zig");
const rgl = @import("../../../rgl/__root__.zig");
const win32 = @import("win32").everything;

const testing = std.testing;

test "windows.present: an image lands on a device context in its colors and place" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var img = try rgl.RgbaImage.init(testing.allocator, 3, 2, .{ .r = 255, .g = 0, .b = 0, .a = 255 });
    defer img.deinit(testing.allocator);
    img.setPixel(2, 1, .{ .r = 10, .g = 20, .b = 30, .a = 0 });

    // a 5 by 4 target, blue-green-red-unused in memory
    var header = std.mem.zeroes(win32.BITMAPINFO);
    header.bmiHeader = .{
        .biSize = @sizeOf(win32.BITMAPINFOHEADER),
        .biWidth = 5,
        .biHeight = -4,
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = win32.BI_RGB,
        .biSizeImage = 0,
        .biXPelsPerMeter = 0,
        .biYPelsPerMeter = 0,
        .biClrUsed = 0,
        .biClrImportant = 0,
    };
    const dc = win32.CreateCompatibleDC(null);
    defer _ = win32.DeleteDC(dc);
    var bits: ?*anyopaque = null;
    const bitmap = win32.CreateDIBSection(dc, &header, win32.DIB_RGB_COLORS, &bits, null, 0) orelse return error.TestUnexpectedResult;
    defer _ = win32.DeleteObject(bitmap);
    const old = win32.SelectObject(dc, bitmap);
    defer _ = win32.SelectObject(dc, old);
    const pixels: [*]u8 = @ptrCast(bits orelse return error.TestUnexpectedResult);
    @memset(pixels[0 .. 5 * 4 * 4], 0);

    var small: [6 * 4 - 1]u8 = undefined;
    try testing.expectError(error.BufferTooSmall, present.drawImage(dc, 1, 1, &img, &small));
    var bgra: [6 * 4]u8 = undefined;
    try present.drawImage(dc, 1, 1, &img, &bgra);
    _ = win32.GdiFlush();

    const at = struct {
        fn bgr(p: [*]u8, x: usize, y: usize) [3]u8 {
            const i = (y * 5 + x) * 4;
            return .{ p[i], p[i + 1], p[i + 2] };
        }
    }.bgr;
    try testing.expectEqual([3]u8{ 0, 0, 0 }, at(pixels, 0, 0));
    try testing.expectEqual([3]u8{ 0, 0, 255 }, at(pixels, 1, 1));
    try testing.expectEqual([3]u8{ 0, 0, 255 }, at(pixels, 2, 1));
    try testing.expectEqual([3]u8{ 30, 20, 10 }, at(pixels, 3, 2));
    try testing.expectEqual([3]u8{ 0, 0, 0 }, at(pixels, 4, 2));
    try testing.expectEqual([3]u8{ 0, 0, 0 }, at(pixels, 1, 3));
}
