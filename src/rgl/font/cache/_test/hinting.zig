//! Tests: hinted runs at a size between whole pixels are about as wide as
//! unhinted ones (issue N259).

const std = @import("std");
const rstd = @import("rstd");
const font = rstd.rgl.font.cache;
const fonts = @import("fonts.zig");

const testing = std.testing;

const pangram = "The quick brown fox jumps over the lazy dog 0123456789";

fn width(cache: *font.Cache, tag: font.Tag, size: f32, flags: font.RasterFlags) !f32 {
    return (try cache.runFromString(tag, size, 0, 0, flags, pangram)).dim.x;
}

test "font cache: hinted runs at 11 points are as wide as unhinted ones, give or take rounding" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    for ([_][]const u8{ fonts.segoe, fonts.consolas }) |path| {
        const tag = try fonts.open(&cache, path);
        const unhinted = try width(&cache, tag, 11, .{});
        try testing.expectApproxEqAbs(unhinted, try width(&cache, tag, 11, .{ .hinted = true }), 2);
        // autohinted at the size itself, at every size; the bytecode takes the
        // whole ppem (as DirectWrite does), so its advances may round apart
        for ([_]f32{ 8, 9, 10, 11, 12, 13, 14, 16 }) |size| {
            try testing.expectApproxEqAbs(try width(&cache, tag, size, .{}), try width(&cache, tag, size, .{ .hinted = true, .smooth = true }), 2);
        }
    }
}

test "font cache: accented letters hint at every size and raster mode" {
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    for ([_][]const u8{ fonts.segoe, fonts.consolas }) |path| {
        const tag = try fonts.open(&cache, path);
        for ([_]f32{ 8, 9, 10, 11, 12, 14, 16, 20 }) |size| {
            for ([_]font.RasterFlags{ .{ .hinted = true }, .{ .hinted = true, .smooth = true } }) |flags| {
                _ = try cache.runFromString(tag, size, 0, 0, flags, "\u{e9}\u{e8}\u{ea}\u{eb}\u{e0}\u{e7}\u{f1}\u{f6}\u{fc}\u{c9}\u{c5}\u{e5}\u{ef}");
            }
        }
    }
}
