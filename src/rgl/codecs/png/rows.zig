//! A PNG written row by row to a writer, so that the pixels need not be one
//! image in memory. From Phosphor's `render/png.zig`.

const std = @import("std");
const rstd = @import("rstd");
const flate = std.compress.flate;

const png = rstd.rgl.codecs.png;
const zigstd = rstd.zigstd;
const Allocator = zigstd.Allocator;
const StdIo = zigstd.StdIo;
const Crc32 = std.hash.Crc32;

/// What `encodeRows` can fail with.
pub const EncodeRowsError = Allocator.Error || StdIo.Writer.Error;

pub const RowsOptions = struct {
    color_type: png.ColorType = .RGBA,
    level: flate.Compress.Options = .default,
};

/// Writes a non-interlaced, filter-type-0 PNG of 8 bits per channel whose
/// rows come from `source.row(y, bytes)`: `bytes` takes the row's channels as
/// PNG orders them (R, G, B and, for RGBA, A). The compressed data is held
/// until the last row, as one `IDAT`.
pub fn encodeRows(alloc: Allocator, out: *StdIo.Writer, width: u32, height: u32, options: RowsOptions, source: anytype) EncodeRowsError!void {
    try out.writeAll(&png.signature);
    var ihdr: png.IHdr = .{
        .width = width,
        .height = height,
        .bit_depth = 8,
        .color_type = options.color_type,
        .compression_method = 0,
        .filter_method = 0,
        .interlace_method = 0,
    };
    var header: [png.IHdr.size]u8 = undefined;
    ihdr.toBytes(&header);
    try writeChunk(out, .IHDR, &header);

    var idat: StdIo.Writer.Allocating = .init(alloc);
    defer idat.deinit();
    try idat.ensureUnusedCapacity(64);
    const window = try alloc.alloc(u8, 2 * flate.max_window_len);
    defer alloc.free(window);
    // an allocating writer fails only when its allocator does
    var compressor = flate.Compress.init(&idat.writer, window, .zlib, options.level) catch return error.OutOfMemory;
    const line = try alloc.alloc(u8, 1 + ihdr.bytesPerPixel() * @as(usize, width));
    defer alloc.free(line);
    line[0] = 0; // filter type: None
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        source.row(y, line[1..]);
        compressor.writer.writeAll(line) catch return error.OutOfMemory;
    }
    compressor.finish() catch return error.OutOfMemory;
    try writeChunk(out, .IDAT, idat.written());
    try writeChunk(out, .IEND, &.{});
}

fn writeChunk(out: *StdIo.Writer, chunk_type: png.PngChunkType, data: []const u8) StdIo.Writer.Error!void {
    try out.writeInt(u32, @intCast(data.len), .big);
    const tag = @tagName(chunk_type);
    try out.writeAll(tag);
    try out.writeAll(data);
    var crc: Crc32 = .init();
    crc.update(tag);
    crc.update(data);
    try out.writeInt(u32, crc.final(), .big);
}

test "encodeRows writes RGB rows that decode reads back" {
    const alloc = zigstd.testAllocator;
    const Rows = struct {
        fn row(_: *const @This(), y: u32, bytes: []u8) void {
            for (bytes, 0..) |*byte, i| byte.* = @intCast(10 * y + i);
        }
    };
    var file: StdIo.Writer.Allocating = .init(alloc);
    defer file.deinit();
    try encodeRows(alloc, &file.writer, 2, 3, .{ .color_type = .RGB, .level = .level_4 }, &Rows{});

    var decoded = try png.decode(alloc, file.written(), .{});
    defer decoded.deinit(alloc);
    try zigstd.testExpectEqual(2, decoded.width);
    try zigstd.testExpectEqual(3, decoded.height);
    const last = decoded.data[5];
    try zigstd.testExpectEqual(23, last.r);
    try zigstd.testExpectEqual(24, last.g);
    try zigstd.testExpectEqual(25, last.b);
    try zigstd.testExpectEqual(0xFF, last.a);
}
