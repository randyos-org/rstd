const std = @import("std");

const RgbaImage = @import("../image.zig").RgbaImage;
const png = @import("png/__root__.zig");
const bytes = @import("../../bytes.zig");

const zigstd = @import("../../zigstd.zig");
const Allocator = zigstd.Allocator;
const StdIo = zigstd.StdIo;

const appendIntLE = bytes.appendIntLE;

/// packs PNG-encoded images (Vista+ supports PNG entries) into one .ico, `name` in `dir`
pub fn writeICO(allocator: Allocator, io: StdIo, dir: StdIo.Dir, name: []const u8, imgs: []const RgbaImage) !void {
    const Entry = struct { w: u32, h: u32, png: []const u8 };
    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(allocator);

    for (imgs) |im| {
        const png_bytes = try png.encode(allocator, &im);
        try entries.append(allocator, .{ .w = im.width, .h = im.height, .png = png_bytes });
    }

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    // ICONDIR
    try appendIntLE(allocator, &out, u16, 0); // reserved
    try appendIntLE(allocator, &out, u16, 1); // type: icon
    try appendIntLE(allocator, &out, u16, entries.items.len);

    var offset: u32 = 6 + 16 * @as(u32, @intCast(entries.items.len));
    for (entries.items) |e| {
        const dim = struct {
            fn f(v: u32) u8 {
                if (v >= 256) return 0; // 0 means 256 in the ICO spec
                return @intCast(v);
            }
        }.f;
        try out.append(allocator, dim(e.w));
        try out.append(allocator, dim(e.h));
        try out.append(allocator, 0); // color palette
        try out.append(allocator, 0); // reserved
        try appendIntLE(allocator, &out, u16, 1); // planes
        try appendIntLE(allocator, &out, u16, 32); // bpp
        try appendIntLE(allocator, &out, u32, e.png.len); // bytes
        try appendIntLE(allocator, &out, u32, offset); // offset
        offset += @intCast(e.png.len);
    }
    for (entries.items) |e| {
        try out.appendSlice(allocator, e.png);
        allocator.free(e.png);
    }

    try dir.writeFile(io, .{ .sub_path = name, .data = out.items });
}

test "writeICO produces a valid one-entry ICONDIR header" {
    const alloc = zigstd.testAllocator;
    const getU16LE = bytes.getU16LE;
    var threaded: StdIo.Threaded = .init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var img = try RgbaImage.init(alloc, 4, 4, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    defer img.deinit(alloc);

    var tmp = zigstd.testTmpDir(.{});
    defer tmp.cleanup();
    const path = "out.ico";
    try writeICO(alloc, io, tmp.dir, path, &.{img});

    const written = try tmp.dir.readFileAlloc(io, path, alloc, .unlimited);
    defer alloc.free(written);
    // ICONDIR: reserved=0, type=1 (icon), count=1
    try zigstd.testExpectEqual(@as(u16, 0), getU16LE(written));
    try zigstd.testExpectEqual(@as(u16, 1), getU16LE(written[2..]));
    try zigstd.testExpectEqual(@as(u16, 1), getU16LE(written[4..]));
}
