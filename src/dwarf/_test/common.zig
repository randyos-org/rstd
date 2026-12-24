//! What the DWARF tests share: the test programs and their sections.

const std = @import("std");
const bins = @import("rstd_test_bins");
const dwarf = @import("../__root__.zig");
const pe = @import("../../pe/__root__.zig");

const gpa = std.testing.allocator;

/// A build of `test/bins/dwarf.c`.
pub const Program = struct { image: []const u8, version: u16, optimized: bool = false };

pub const programs = [_]Program{
    .{ .image = bins.dwarf4_c_image, .version = 4 },
    .{ .image = bins.dwarf5_c_image, .version = 5 },
    .{ .image = bins.dwarf5_opt_c_image, .version = 5, .optimized = true },
};

pub const source = bins.dwarf5_c_src;

pub fn sectionsOf(image: []const u8) !dwarf.Sections {
    var info: pe.BinInfo = try .init(gpa, image);
    defer info.deinit(gpa);
    return .fromPe(&info, image);
}
