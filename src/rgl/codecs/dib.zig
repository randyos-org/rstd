//! Windows' device-independent bitmaps as the clipboard gives them
//! (`CF_DIB`): a `BITMAPINFOHEADER` or a newer header, then the rows, in 24
//! or 32 bits a pixel, uncompressed or with color masks.

const std = @import("std");
const rstd = @import("rstd");
const color = rstd.rgl.color;
const RgbaImage = @import("../image.zig").RgbaImage;

const Allocator = std.mem.Allocator;
const RGBA = color.RGBA;

pub const DecodeError = Allocator.Error || error{
    /// The header or the rows run past the end of the input.
    Truncated,
    /// Other than 24 or 32 bits a pixel, or a compression of another kind.
    UnsupportedFormat,
    /// A width or height of 0, or below it for the width.
    EmptyImage,
};

const bi_rgb = 0;
const bi_bitfields = 3;
const bi_alphabitfields = 6;
const info_header = 40;

/// The image of `data`, in `gpa`. Alpha is taken where the bitmap has some:
/// one whose alpha is 0 everywhere is opaque, as programs leave it unset.
pub fn decode(gpa: Allocator, data: []const u8) DecodeError!RgbaImage {
    const size = try int(u32, data, 0);
    if (size < info_header) return error.UnsupportedFormat;
    const w = try int(i32, data, 4);
    const h = try int(i32, data, 8);
    if (w <= 0 or h == 0 or h == std.math.minInt(i32)) return error.EmptyImage;
    const bits = try int(u16, data, 14);
    const compression = try int(u32, data, 16);
    const palette = try int(u32, data, 32);
    if (bits != 24 and bits != 32) return error.UnsupportedFormat;
    var masks: [4]u32 = .{ 0x00ff0000, 0x0000ff00, 0x000000ff, 0xff000000 };
    // the masks follow a header that has no room for them
    var after: usize = 0;
    switch (compression) {
        bi_rgb => {},
        bi_bitfields, bi_alphabitfields => {
            if (bits != 32) return error.UnsupportedFormat;
            for (masks[0..3], 0..) |*m, i| m.* = try int(u32, data, info_header + i * 4);
            if (size == info_header) {
                after = if (compression == bi_alphabitfields) 16 else 12;
                masks[3] = if (compression == bi_alphabitfields) try int(u32, data, info_header + 12) else 0;
            } else masks[3] = if (size >= info_header + 16) try int(u32, data, info_header + 12) else 0;
        },
        else => return error.UnsupportedFormat,
    }
    const width: usize = @intCast(w);
    const height: usize = @abs(h);
    const stride = std.mem.alignForward(usize, width * bits / 8, 4);
    const start = @as(usize, size) + after + @as(usize, palette) * 4;
    if (start > data.len) return error.Truncated;
    const rows = data[start..];
    if (rows.len / stride < height) {
        // the last row's padding may be left out
        if (rows.len < stride * (height - 1) + width * bits / 8) return error.Truncated;
    }
    var out: RgbaImage = try .init(gpa, @intCast(width), @intCast(height), null);
    errdefer out.deinit(gpa);
    var any_alpha = false;
    for (0..height) |y| {
        // the bottom row comes first, unless the height is below 0
        const line = rows[(if (h > 0) height - 1 - y else y) * stride ..];
        for (out.row(@intCast(y)), 0..) |*p, x| {
            if (bits == 24) {
                const b = line[x * 3 ..][0..3];
                p.* = .{ .r = b[2], .g = b[1], .b = b[0], .a = 255 };
                continue;
            }
            const v = std.mem.readInt(u32, line[x * 4 ..][0..4], .little);
            p.* = .{ .r = part(v, masks[0]), .g = part(v, masks[1]), .b = part(v, masks[2]), .a = part(v, masks[3]) };
            any_alpha = any_alpha or p.a != 0;
        }
    }
    if (!any_alpha) for (out.data) |*p| {
        p.a = 255;
    };
    return out;
}

/// The bits of `mask` in `v`, scaled to a byte; 0 for no mask.
fn part(v: u32, mask: u32) u8 {
    if (mask == 0) return 0;
    const shift: u5 = @intCast(@ctz(mask));
    const most: u64 = mask >> shift;
    const n: u64 = (v & mask) >> shift;
    return @intCast((n * 255 + most / 2) / most);
}

fn int(comptime T: type, data: []const u8, at: usize) error{Truncated}!T {
    if (data.len < at + @sizeOf(T)) return error.Truncated;
    return std.mem.readInt(T, data[at..][0..@sizeOf(T)], .little);
}

const testing = std.testing;

/// A header of `size` bytes and `rest` after it.
fn made(comptime size: u32, w: i32, h: i32, bits: u16, compression: u32, rest: []const u8) ![]u8 {
    const out = try testing.allocator.alloc(u8, size + rest.len);
    @memset(out, 0);
    std.mem.writeInt(u32, out[0..4], size, .little);
    std.mem.writeInt(i32, out[4..8], w, .little);
    std.mem.writeInt(i32, out[8..12], h, .little);
    std.mem.writeInt(u16, out[12..14], 1, .little);
    std.mem.writeInt(u16, out[14..16], bits, .little);
    std.mem.writeInt(u32, out[16..20], compression, .little);
    @memcpy(out[size..], rest);
    return out;
}

test "dib: 24 bits, bottom up, rows padded" {
    const data = try made(40, 1, 2, 24, bi_rgb, &.{ 1, 2, 3, 0, 4, 5, 6, 0 });
    defer testing.allocator.free(data);
    var img = try decode(testing.allocator, data);
    defer img.deinit(testing.allocator);
    try testing.expectEqualDeep(@as([]const RGBA, &.{ .{ .r = 6, .g = 5, .b = 4, .a = 255 }, .{ .r = 3, .g = 2, .b = 1, .a = 255 } }), img.data);
    try testing.expectError(error.Truncated, decode(testing.allocator, data[0 .. data.len - 4]));
    try testing.expectError(error.Truncated, decode(testing.allocator, data[0..20]));
}

test "dib: 32 bits top down with masks after the header, and alpha left unset" {
    const masks = [_]u8{ 0xff, 0, 0, 0, 0, 0xff, 0, 0, 0, 0, 0xff, 0 };
    const data = try made(40, 1, -1, 32, bi_bitfields, &(masks ++ [_]u8{ 9, 8, 7, 0 }));
    defer testing.allocator.free(data);
    var img = try decode(testing.allocator, data);
    defer img.deinit(testing.allocator);
    try testing.expectEqualDeep(@as([]const RGBA, &.{.{ .r = 9, .g = 8, .b = 7, .a = 255 }}), img.data);

    const plain = try made(40, 2, 1, 32, bi_rgb, &.{ 1, 2, 3, 0, 4, 5, 6, 128 });
    defer testing.allocator.free(plain);
    var with = try decode(testing.allocator, plain);
    defer with.deinit(testing.allocator);
    try testing.expectEqual(0, with.data[0].a);
    try testing.expectEqual(128, with.data[1].a);
    const other = try made(40, 2, 1, 8, bi_rgb, &.{ 1, 2, 0, 0 });
    defer testing.allocator.free(other);
    try testing.expectError(error.UnsupportedFormat, decode(testing.allocator, other));
}
